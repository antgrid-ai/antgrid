import { firstUnfinishedDep, isOpenItem, itemReady, keepGoingWaits, positionOf, readyItems } from "./todo-order";
import { draftDigest } from "./draft-digest";
import { goneWait, slotUsage } from "./slots";
import { autoCloseDueAt, cleanupPeriodDays } from "./cleanup-rules";
import {
  DECISION_WIRE_ENDED_MAX,
  LEAD_ANSWERS_WIRE_WINDOW_MS,
  LEAD_STATE_MAX_BYTES,
  LeadRefusal,
  freshStartedAt,
  hasAnswer,
  isReportOnly,
  SHORT_TITLE_MAX,
  TASK_WIRE_TARGET_BYTES,
  USER_MESSAGE_PREVIEW_MAX,
  WIRE_LEAD_ANSWERS_MAX,
  type LeadApproval,
  type LeadApprovalWire,
  type LeadDraftWire,
  type LeadHandOver,
  type LeadHandOverWire,
  type LeadNeedsYou,
  type LeadStateWire,
  type LeadStoreState,
  type LeadTask,
  type LeadTaskDetail,
  type LeadTaskWire,
  type LeadUserMessageWire,
  type LeadWorker,
  type LeadWorkerWire,
  type UserMessage,
} from "./contracts";

type TodosWire = LeadStateWire["todos"];
type ItemWire = TodosWire["items"][number];
type DecisionWire = LeadStateWire["decisions"][number];

const WIRE_APPROVALS_MAX = 50;
const WIRE_NEEDS_YOU_MAX = 50;
const WIRE_WORKERS_MAX = 32;
const WIRE_USER_MESSAGES_MAX = 100;
const WIRE_COMMAND_MAX = 500;
const FIRST_WORDS = 8;
const FULL_QUESTIONS = 3;
const OLD_QUESTION_PROMPT_MAX = 200;
const WIRE_QUOTE_MAX = 200;
const SHED_QUOTE_MAX = 80;
const SHED_EXPECTS_MAX = 40;
const SHED_FAILED_MAX = 80;
const WIRE_ITEMS_MAX = 100;
const WIRE_LEFT_OUT_MAX = 20;
const WIRE_CHANGE_SETS_MAX = 5;
const WIRE_DROPPED_MAX = 20;
const WIRE_PLAN_TITLES_MAX = 30;
/** The task ids a message keeps when the frame is too big. */
const ALSO_TASKS_KEPT = 5;

/** The first words of a message, for the task card's anchor line. The app adds the ellipsis. */
export function firstWords(text: string): string {
  return text.trim().split(/\s+/).filter((w) => w.length > 0).slice(0, FIRST_WORDS).join(" ").slice(0, 200);
}

function preview(text: string): string {
  if (text.length <= USER_MESSAGE_PREVIEW_MAX) return text;
  const cut = text.slice(0, USER_MESSAGE_PREVIEW_MAX);
  // Cutting mid-word would show half a word as the user's own words.
  const space = cut.search(/\s\S*$/);
  return `${(space > 0 ? cut.slice(0, space) : cut).trimEnd()}…`;
}

function isClosed(t: LeadTask): boolean {
  return t.closedAt !== undefined;
}

function openNeedsYou(state: LeadStoreState): LeadNeedsYou[] {
  return state.needsYou.filter((n) => n.resolvedAt === undefined);
}

function heldByLead(n: LeadNeedsYou): boolean {
  return n.waitsOn === "lead";
}

function clip(text: string, max: number): string {
  return text.length <= max ? text : text.slice(0, max);
}

function wireState(task: LeadTask, needsYouIds: readonly string[], workers: readonly LeadWorker[]): LeadTaskWire["state"] {
  if (task.state === "draft") throw new LeadRefusal("INTERNAL", "A draft has no wire state.");
  if (task.state !== "working") return task.state;
  if (needsYouIds.length > 0) return "needs_you";
  if (workers.some((w) => w.taskId === task.id && w.inControl)) return "in_control";
  return "working";
}

function handOverWire(h: LeadHandOver | undefined): { handOver?: LeadHandOverWire } {
  if (!h) return {};
  const { branch: _b, instruction: _i, cancelled: _c, ...handOver } = h;
  return { handOver };
}

function startedTaskWire(
  task: LeadTask,
  state: LeadStoreState,
  needsYouIds: string[],
  held: LeadNeedsYou | undefined,
): LeadTaskWire {
  const live = task.goals.filter((g) => g.state !== "dropped");
  const first = state.userMessages.find((m) => m.id === task.firstMessageId);
  const closesAt = autoCloseDueAt(state, task);
  const waitGone = goneWait(state, task);
  return {
    id: task.id,
    title: task.title,
    short: task.short,
    state: wireState(task, needsYouIds, state.workers),
    order: task.order,
    areas: task.areas,
    asked: task.createdAt,
    firstMessageId: task.firstMessageId,
    firstWords: firstWords(first?.text ?? ""),
    ...(task.finishedAt !== undefined ? { finishedAt: task.finishedAt } : {}),
    ...(closesAt !== undefined ? { closesAt } : {}),
    n: live.filter((g) => g.state === "done").length,
    m: live.length,
    goals: task.goals.map((g) => ({
      id: g.id, title: g.title, ref: g.ref, state: g.state, proofKind: g.proof.kind, expects: g.expects,
      ...(g.proof.kind !== "report" ? { into: g.proof.into } : {}),
      ...(g.replacedBy ? { replacedBy: g.replacedBy } : {}),
      ...(g.replaces ? { replaces: g.replaces } : {}),
      ...(g.assumed ? { assumed: g.assumed } : {}),
      ...(g.changedBecause ? { changedBecause: g.changedBecause } : {}),
      ...(g.needsEvidence ? { needsEvidence: true as const } : {}),
      ...(g.stop ? { stop: { kind: g.stop.kind, ...(g.stop.passedAt !== undefined ? { passed: true as const } : {}) } } : {}),
      ...(g.evidence && g.evidence.length > 0 ? { evidenceCount: g.evidence.length } : {}),
    })),
    ...(task.noBranch ? { noBranch: true as const } : {}),
    ...handOverWire(task.handOver),
    ...(task.answeredAt !== undefined ? { reportAt: task.answeredAt } : {}),
    ...(hasAnswer(task) ? { answeredAt: task.answeredAt } : {}),
    ...(task.changes ? { changes: task.changes } : {}),
    ...(task.todos?.link ? { link: task.todos.link } : {}),
    ...(task.now ? { now: task.now } : {}),
    ...(task.hold ? { hold: task.hold } : {}),
    busy: task.busy !== undefined,
    ...(task.lastActivityAt !== undefined ? { lastActivityAt: task.lastActivityAt } : {}),
    ...(task.doneSummary !== undefined ? { doneSummary: task.doneSummary } : {}),
    ...(task.doneWithoutProof !== undefined ? { doneWithoutProof: task.doneWithoutProof } : {}),
    ...(task.newBranch ? { newBranch: task.newBranch.name } : {}),
    ...(task.pr ? { pr: { url: task.pr.url, at: task.pr.at } } : {}),
    afterTaskIds: task.afterTaskIds,
    ...(task.wake ? { wake: { dueAt: task.wake.dueAt, note: task.wake.note } } : {}),
    ...(task.waitingOn !== undefined ? { waitingOn: task.waitingOn } : {}),
    ...(task.state === "paused" && task.waitingOnTaskId !== undefined ? { waitingOnTaskId: task.waitingOnTaskId } : {}),
    ...(waitGone ? { waitGone } : {}),
    questionWithLead: held
      ? { id: held.id, since: held.since, ...(held.workerId ? { workerId: held.workerId } : {}), ...(held.goalId ? { goalId: held.goalId } : {}) }
      : null,
    needsYouIds,
    safeguardCount: task.safeguards.length,
    routineCount: task.safeguards.filter((s) => s.routine).length,
    reportOnly: isReportOnly(task),
  };
}

function byteSize(value: unknown): number {
  return Buffer.byteLength(JSON.stringify(value));
}

/**
 * The stored goal cap is far above what fits the frame ceiling across a full
 * task list, so a started task sheds goal detail until it is near its share.
 * `n`/`m` still carry the whole count and `get_task` the whole list.
 */
function fitTaskWire(task: LeadTaskWire): LeadTaskWire {
  if (byteSize(task) <= TASK_WIRE_TARGET_BYTES) return task;
  // The note is the cheapest thing to lose: the due time still shows.
  if (task.wake) task = { ...task, wake: { dueAt: task.wake.dueAt, note: "" } };
  if (byteSize(task) <= TASK_WIRE_TARGET_BYTES) return task;
  // What a goal expects is the longest text a goal row carries and the card shows it only on demand.
  task = { ...task, goals: task.goals.map((g) => ({ ...g, expects: clip(g.expects, SHED_EXPECTS_MAX) })) };
  if (byteSize(task) <= TASK_WIRE_TARGET_BYTES) return task;
  // The link is reachable from the to-do item and get_task, so it goes before any goal row does.
  if (task.link) {
    const { link: _l, ...rest } = task;
    task = rest;
    if (byteSize(task) <= TASK_WIRE_TARGET_BYTES) return task;
  }
  if (task.goals.some((g) => g.changedBecause !== undefined)) {
    task = { ...task, goals: task.goals.map(({ changedBecause: _c, ...g }) => g) };
    if (byteSize(task) <= TASK_WIRE_TARGET_BYTES) return task;
  }
  let base = task;
  // A done goal whose stop is not passed may be what the task waits at, and a finished task's merge says where its work is.
  let goals = base.goals.filter((g) =>
    g.state === "open" || g.state === "active" ||
    (g.state === "done" && ((g.stop !== undefined && !g.stop.passed) || (task.state === "done" && g.proofKind === "merge"))));
  const withGoals = (): LeadTaskWire => ({ ...base, goals });
  if (byteSize(withGoals()) > TASK_WIRE_TARGET_BYTES) {
    goals = goals.map((g) => (g.title.length > SHORT_TITLE_MAX ? { ...g, title: `${g.title.slice(0, SHORT_TITLE_MAX - 1)}…` } : g));
  }
  const failed = base.handOver?.failed;
  if (failed && byteSize(withGoals()) > TASK_WIRE_TARGET_BYTES) {
    base = { ...base, handOver: { ...base.handOver!, failed: { ...failed, message: clip(failed.message, SHED_FAILED_MAX) } } };
  }
  while (goals.length > 0 && byteSize(withGoals()) > TASK_WIRE_TARGET_BYTES) goals = goals.slice(0, -1);
  return withGoals();
}

function endedAtOf(d: DecisionWire): number {
  return d.endedAt ?? d.at;
}

/**
 * Last resort when the whole frame still overflows. What the owner reads last
 * goes first: answers the Lead already gave, then ended decisions, then
 * to-do history, and only then the goal rows and option lists of the tasks.
 */
function fitFrame(frame: LeadStateWire): LeadStateWire {
  const over = (f: LeadStateWire) => byteSize(f) > LEAD_STATE_MAX_BYTES;
  if (!over(frame)) return frame;
  let f = frame;

  // Newest first, so the oldest is last.
  while (over(f) && f.leadAnswers.length > 0) f = { ...f, leadAnswers: f.leadAnswers.slice(0, -1) };

  const ended = f.decisions.filter((d) => d.state !== "live").sort((a, b) => endedAtOf(a) - endedAtOf(b));
  for (const d of ended) {
    if (!over(f)) break;
    f = { ...f, decisions: f.decisions.filter((x) => x.id !== d.id) };
  }
  if (over(f)) {
    const oldestLive = f.decisions.filter((d) => d.state === "live").sort((a, b) => a.at - b.at);
    for (const d of oldestLive) {
      if (!over(f)) break;
      if (d.quote.length <= SHED_QUOTE_MAX) continue;
      f = { ...f, decisions: f.decisions.map((x) => (x.id === d.id ? { ...x, quote: clip(x.quote, SHED_QUOTE_MAX), quoteClipped: true } : x)) };
    }
  }
  if (over(f)) {
    const oldestLive = f.decisions.filter((d) => d.state === "live" && d.why !== undefined).sort((a, b) => a.at - b.at);
    for (const d of oldestLive) {
      if (!over(f)) break;
      f = { ...f, decisions: f.decisions.map((x) => { if (x.id !== d.id) return x; const { why: _w, ...rest } = x; return rest; }) };
    }
  }

  const todos = (patch: Partial<TodosWire>): LeadStateWire => ({ ...f, todos: { ...f.todos, ...patch } });
  while (over(f) && f.todos.dropped.length > 0) f = todos({ dropped: f.todos.dropped.slice(0, -1) });
  while (over(f) && f.todos.leftOut.length > 0) f = todos({ leftOut: f.todos.leftOut.slice(0, -1) });
  while (over(f) && f.todos.changeSets.length > 1) f = todos({ changeSets: f.todos.changeSets.slice(1) });
  if (over(f)) {
    const items = [...f.todos.items];
    for (let i = items.length - 1; i >= 0 && over(f); i--) {
      if (items[i]!.link === undefined) continue;
      const { link: _k, ...rest } = items[i]!;
      items[i] = rest;
      f = todos({ items });
    }
  }
  if (over(f)) {
    const items = [...f.todos.items];
    for (let i = items.length - 1; i >= 0 && over(f); i--) {
      if (items[i]!.why === undefined) continue;
      const { why: _w, ...rest } = items[i]!;
      items[i] = rest;
      f = todos({ items });
    }
  }

  // A rule cited by every task would otherwise cost the tasks their goals.
  if (over(f)) f = { ...f, userMessages: f.userMessages.map((m) => ((m.alsoTaskIds?.length ?? 0) > ALSO_TASKS_KEPT ? { ...m, alsoTaskIds: m.alsoTaskIds!.slice(-ALSO_TASKS_KEPT) } : m)) };

  if (!over(f)) return f;
  let size = byteSize(f);
  const tasks = [...f.tasks];
  const order = tasks
    .map((t, i) => ({ i, bytes: t.state === "draft" ? 0 : byteSize(t.goals), over: t.state === "done" || t.state === "cancelled" }))
    // The goals of work still going on are what the owner is following.
    .sort((a, b) => Number(b.over) - Number(a.over) || b.bytes - a.bytes);
  for (const { i, bytes } of order) {
    if (size <= LEAD_STATE_MAX_BYTES || bytes === 0) break;
    const t = tasks[i]!;
    if (t.state === "draft") continue;
    tasks[i] = { ...t, goals: [] };
    size -= bytes - 2;
  }
  f = { ...f, tasks };

  // Old messages keep their words and lose the chips first: triage is context for recent ones.
  const messages = [...f.userMessages];
  for (let i = 0; i < messages.length && over(f); i++) {
    const { triage: _t, alsoTaskIds: _a, answerTo: _n, ...rest } = messages[i]!;
    messages[i] = rest;
    f = { ...f, userMessages: messages };
  }

  size = byteSize(f);
  let needsYou = f.needsYou;
  if (size > LEAD_STATE_MAX_BYTES) {
    needsYou = [...needsYou];
    const oldestFirst = (keep: (n: LeadNeedsYou) => boolean) =>
      needsYou
        .map((n, i) => ({ n, i }))
        .filter(({ n }) => keep(n))
        .sort((a, b) => a.n.since - b.n.since);
    // The owner's plain wording is rewritten to fit before the agent's own list is touched.
    for (const { n, i } of oldestFirst((x) => (x.plain?.options.some((o) => o.detail !== undefined) ?? false))) {
      if (size <= LEAD_STATE_MAX_BYTES) break;
      const before = byteSize(n);
      const plain = { ...n.plain!, options: n.plain!.options.map(({ detail: _d, ...o }) => o) };
      const next = { ...n, plain };
      needsYou[i] = next;
      size -= before - byteSize(next);
    }
    // Then option lists go oldest first, and the rows themselves stay.
    for (const { n, i } of oldestFirst((x) => (x.question?.options?.length ?? 0) > 0)) {
      if (size <= LEAD_STATE_MAX_BYTES) break;
      const q = n.question!;
      const before = byteSize(n);
      const { options: _o, ...rest } = q;
      const next = { ...n, question: { ...rest, more: (q.more ?? 0) + (q.options?.length ?? 0) } };
      needsYou[i] = next;
      size -= before - byteSize(next);
    }
    // The question on a goal with no proof stands without the line saying why.
    for (const { n, i } of oldestFirst((x) => x.kind === "no_proof" && x.detail !== undefined)) {
      if (size <= LEAD_STATE_MAX_BYTES) break;
      const { detail: _d, ...next } = n;
      needsYou[i] = next;
      size -= byteSize(n) - byteSize(next);
    }
  }
  return { ...f, needsYou };
}

function draftWire(task: LeadTask, state: LeadStoreState, needsYouIds: string[]): LeadDraftWire {
  const { history: _h, historyDropped: _d, stall: _s, earlierTaskIds: _e, handOver, todos, ...rest } = task;
  const first = state.userMessages.find((m) => m.id === task.firstMessageId);
  const meta = todos ? (({ changes: _c, pending: _p, ...kept }) => kept)(todos) : undefined;
  return { ...rest, ...handOverWire(handOver), ...(meta ? { todos: meta } : {}), state: "draft", firstWords: firstWords(first?.text ?? ""), needsYouIds, digest: draftDigest(task) };
}

function approvalWire(a: LeadApproval): LeadApprovalWire {
  const { permission: _p, lineText, ...rest } = a;
  // A held line is shown as the command; its text never rides separately.
  return lineText !== undefined && a.kind === "hard_line"
    ? { ...rest, command: lineText.slice(0, WIRE_COMMAND_MAX) || rest.command }
    : rest;
}

/**
 * Questions arrive in bursts from multi-field forms, and the 64 KB frame must
 * still hold a full task list while fitFrame never sheds needsYou rows. Only
 * the newest open questions keep their options and plain wording; older ones
 * shrink to a prompt and a count of what was cut.
 */
function needsYouWire(rows: LeadNeedsYou[]): LeadNeedsYou[] {
  const newestQuestions = new Set(
    rows
      .filter((n) => n.kind === "worker_question" && n.question)
      .sort((a, b) => b.since - a.since)
      .slice(0, FULL_QUESTIONS)
      .map((n) => n.id),
  );
  return rows.map((n) => {
    if (n.kind !== "worker_question" || !n.question || newestQuestions.has(n.id)) return n;
    const { options, ...rest } = n.question;
    const { plain: _p, ...row } = n;
    const more = (n.question.more ?? 0) + (options?.length ?? 0);
    return {
      ...row,
      question: {
        ...rest,
        prompt: rest.prompt.slice(0, OLD_QUESTION_PROMPT_MAX),
        ...(more > 0 ? { more } : {}),
      },
    };
  });
}

function workerWire(w: LeadWorker, running: boolean, exited: LeadNeedsYou | undefined): LeadWorkerWire {
  return {
    sessionId: w.sessionId,
    taskId: w.taskId,
    tool: w.tool,
    branch: w.branch,
    checkoutKind: w.checkoutKind,
    ...(w.handedOver ? { handedOver: true as const } : {}),
    running,
    wantRunning: w.wantRunning,
    inControl: w.inControl !== undefined,
    ...(w.inControl ? { inControlSince: w.inControl.since, inControlVia: w.inControl.via } : {}),
    ...(exited
      ? {
          exited: {
            code: typeof exited.detail?.code === "number" ? exited.detail.code : null,
            ...(typeof exited.detail?.during === "string" ? { during: exited.detail.during.slice(0, 64) } : {}),
          },
        }
      : {}),
  };
}

function userMessageWire(m: UserMessage): LeadUserMessageWire {
  return {
    id: m.id, at: m.at, taskId: m.taskId, binding: m.binding, via: m.via as LeadUserMessageWire["via"], preview: preview(m.text),
    ...(m.triage ? { triage: m.triage } : {}),
    ...(m.alsoTaskIds && m.alsoTaskIds.length > 0 ? { alsoTaskIds: m.alsoTaskIds } : {}),
    ...(m.answerTo ? { answerTo: m.answerTo } : {}),
    ...(m.handOver ? { handOver: { sessionId: m.handOver.sessionId, name: m.handOver.name } } : {}),
  };
}

function decisionWire(d: LeadStoreState["decisions"][number]): DecisionWire {
  return {
    id: d.id,
    text: d.text,
    quote: clip(d.quote, WIRE_QUOTE_MAX),
    quoteClipped: d.quote.length > WIRE_QUOTE_MAX,
    ...(d.why ? { why: clip(d.why.quote, WIRE_QUOTE_MAX) } : {}),
    scope: d.scope,
    taskId: d.taskId,
    scopeBy: d.scopeBy,
    state: d.state,
    ...(d.replaces ? { replaces: d.replaces } : {}),
    ...(d.replacedBy ? { replacedBy: d.replacedBy } : {}),
    at: d.at,
    ...(d.endedAt !== undefined ? { endedAt: d.endedAt } : {}),
    ...(d.endedBy ? { endedBy: d.endedBy } : {}),
  };
}

function decisionsWire(state: LeadStoreState, open: ReadonlySet<string>): DecisionWire[] {
  const visible = state.decisions.filter((d) => d.taskId === null || open.has(d.taskId));
  const live = visible.filter((d) => d.state === "live").sort((a, b) => b.at - a.at);
  const ended = visible
    .filter((d) => d.state !== "live")
    .sort((a, b) => (b.endedAt ?? b.at) - (a.endedAt ?? a.at))
    .slice(0, DECISION_WIRE_ENDED_MAX);
  return [...live, ...ended].map(decisionWire);
}

function leadAnswersWire(state: LeadStoreState, open: ReadonlySet<string>, now: number): LeadStateWire["leadAnswers"] {
  const out: LeadStateWire["leadAnswers"] = [];
  const rows = state.needsYou
    .filter((n) => n.answeredBy === "lead" && n.resolvedAt !== undefined && n.leadAnswer && n.taskId !== null && open.has(n.taskId))
    .filter((n) => now - n.resolvedAt! <= LEAD_ANSWERS_WIRE_WINDOW_MS)
    .sort((a, b) => b.resolvedAt! - a.resolvedAt!);
  for (const n of rows.slice(0, WIRE_LEAD_ANSWERS_MAX)) {
    out.push({
      id: n.id,
      taskId: n.taskId!,
      at: n.resolvedAt!,
      summary: n.leadAnswer!.summary,
      reason: n.leadAnswer!.reason,
      basis: n.leadAnswer!.basis,
      agentQuestion: clip(n.question?.prompt.trim() || "An agent question", 200),
    });
  }
  return out;
}

function itemWire(t: LeadTask, state: LeadStoreState, titles: ReadonlyMap<string, string>): ItemWire {
  const b = t.todos!;
  const suggested = b.suggested !== undefined && b.confirmed === undefined;
  const waitsOn = firstUnfinishedDep(state, t)?.title;
  const foundIn = b.foundInTaskId ? titles.get(b.foundInTaskId) : undefined;
  return {
    id: t.id,
    title: t.title,
    short: t.short,
    position: suggested ? 0 : positionOf(state, t.id),
    source: b.source,
    ...(b.fromFile ? { fromFile: b.fromFile } : {}),
    ...(b.link ? { link: b.link } : {}),
    ...(foundIn ? { foundInTitle: foundIn } : {}),
    ...(b.why ? { why: b.why } : {}),
    afterTaskIds: t.afterTaskIds,
    ...(waitsOn ? { waitsOn } : {}),
    ...(b.confirmed ? { confirmedAt: b.confirmed.at } : {}),
    ...(b.needsOk ? { needsOk: { reason: b.needsOk.reason } } : {}),
    suggested,
    handPlaced: b.handPlaced,
    ready: itemReady(state, t),
    ...(b.orderNote ? { orderNote: b.orderNote } : {}),
    ...(t.firstMessageId ? { firstMessageId: t.firstMessageId } : {}),
    digest: draftDigest(t),
  };
}

function todosWire(state: LeadStoreState, leadUp: boolean): TodosWire {
  const b = state.todos;
  const titles = new Map(state.tasks.map((t) => [t.id, t.title]));
  const itemTasks = state.tasks.filter(isOpenItem).sort((a, b2) => a.order - b2.order);
  const items = itemTasks.map((t) => itemWire(t, state, titles));
  items.sort((a, b2) => {
    if (a.suggested !== b2.suggested) return a.suggested ? 1 : -1;
    return a.position - b2.position;
  });

  const waits = keepGoingWaits(state, leadUp);
  const nextReadyId = readyItems(state)[0]?.id;

  const plans = b.plans.filter((p) => p.status === "waiting");
  const lastConfirmed = b.plans.filter((p) => p.status === "confirmed").sort((a, b2) => (b2.confirmedAt ?? b2.at) - (a.confirmedAt ?? a.at))[0];
  if (lastConfirmed) plans.push(lastConfirmed);
  const resolved = new Map(state.needsYou.map((n) => [n.id, n.resolvedAt !== undefined]));

  const changeIndex = new Map<string, { task: LeadTask; change: NonNullable<LeadTask["todos"]>["changes"][number] }>();
  for (const t of state.tasks) for (const c of t.todos?.changes ?? []) changeIndex.set(c.id, { task: t, change: c });

  const dropped = state.tasks
    .filter((t) => t.todos?.dropped !== undefined)
    .sort((a, b2) => b2.todos!.dropped!.at - a.todos!.dropped!.at);
  // A dropped item has no line to act on; the Dropped group still lists it.
  const gone = new Set(dropped.map((t) => t.id));

  return {
    keepGoing: b.keepGoing,
    ...(waits ? { keepGoingWaits: true } : {}),
    items: items.slice(0, WIRE_ITEMS_MAX),
    plans: plans.map((p) => ({
      id: p.id,
      at: p.at,
      status: p.status,
      sourceLabel: p.source.kind === "file" ? p.source.path : p.source.kind === "tracker" ? p.source.name : "Chat",
      sourceKind: p.source.kind,
      itemCount: p.items.length,
      itemTitles: p.items.slice(0, WIRE_PLAN_TITLES_MAX).map((i) => i.title),
      questionIds: p.questionIds,
      ...(p.askedBy ? { askedBy: p.askedBy } : {}),
      ...(p.confirmedAt !== undefined ? { confirmedAt: p.confirmedAt } : {}),
      // A row pruned from the store was resolved long ago.
      answered: p.questionIds.filter((id) => resolved.get(id) !== false).length,
    })),
    leftOut: [...b.leftOut].sort((a, b2) => b2.at - a.at).slice(0, WIRE_LEFT_OUT_MAX).map((l) => ({ id: l.id, text: l.text, why: l.why, at: l.at })),
    changeSets: b.changeSets.slice(-WIRE_CHANGE_SETS_MAX).map((cs) => ({
      id: cs.id,
      at: cs.at,
      ...(cs.finishedTaskId ? { finishedTaskId: cs.finishedTaskId } : {}),
      ...(cs.nextUpTaskId && gone.has(cs.nextUpTaskId)
        ? { nextUp: "none" as const }
        : { ...(cs.nextUpTaskId ? { nextUpTaskId: cs.nextUpTaskId } : {}), nextUp: cs.nextUp }),
      changes: cs.changeIds.flatMap((id) => {
        const hit = changeIndex.get(id);
        if (!hit || gone.has(hit.task.id)) return [];
        return [{
          kind: hit.change.kind,
          title: hit.task.title,
          ...(hit.change.reason ? { why: hit.change.reason } : {}),
          actor: hit.change.actor,
          taskId: hit.task.id,
        }];
      }),
    })),
    dropped: dropped.slice(0, WIRE_DROPPED_MAX).map((t) => {
      const d = t.todos!.dropped!;
      return {
        id: t.id,
        title: t.title,
        at: d.at,
        by: d.by,
        ...(d.reason ? { reason: d.reason } : {}),
        ...(d.leadSuggested ? { leadSuggested: d.leadSuggested } : {}),
      };
    }),
    droppedCount: dropped.length,
    ...(nextReadyId ? { nextReadyId } : {}),
  };
}

export function buildLeadStateWire(input: {
  state: LeadStoreState;
  projectId: string;
  now: number;
  storeUnreadable: boolean;
  storeWriteFailing: boolean;
  quiet: boolean;
  running: (sessionId: string) => boolean;
  compacting?: boolean;
  /** Rows in the done record. */
  doneCount: number;
}): LeadStateWire {
  const { state, projectId, now, quiet } = input;
  if (input.storeUnreadable) {
    return {
      projectId, at: now, storeUnreadable: true, lead: null,
      tasks: [], approvals: [], needsYou: [], workers: [], userMessages: [], quiet,
      leadAnswers: [], decisions: [],
      todos: { keepGoing: false, items: [], plans: [], leftOut: [], changeSets: [], dropped: [], droppedCount: 0 },
      doneCount: input.doneCount,
    };
  }

  // A row the Lead still holds is not the owner's yet: it neither dots its task nor rides the frame.
  const unresolved = openNeedsYou(state).filter((n) => !heldByLead(n));
  const heldRows = openNeedsYou(state).filter(heldByLead);
  const idsByTask = new Map<string, string[]>();
  for (const n of unresolved) {
    if (n.taskId === null) continue;
    const ids = idsByTask.get(n.taskId) ?? [];
    ids.push(n.id);
    idsByTask.set(n.taskId, ids);
  }
  const heldByTask = new Map<string, LeadNeedsYou>();
  for (const n of heldRows) {
    if (n.taskId === null) continue;
    const prev = heldByTask.get(n.taskId);
    if (!prev || n.since > prev.since) heldByTask.set(n.taskId, n);
  }

  const visible = state.tasks.filter((t) => !isClosed(t)).sort((a, b) => a.order - b.order);
  const visibleIds = new Set(visible.map((t) => t.id));
  // Confirmed drafts and suggestions live in todos.items; only drafts still awaiting a confirm card stay here.
  const cards = visible.filter((t) => !isOpenItem(t));
  const tasks = cards.map((t) => {
    const ids = idsByTask.get(t.id) ?? [];
    return t.state === "draft" ? draftWire(t, state, ids) : fitTaskWire(startedTaskWire(t, state, ids, heldByTask.get(t.id)));
  });

  const exitedByWorker = new Map<string, LeadNeedsYou>();
  for (const n of unresolved) if (n.kind === "worker_exited" && n.workerId) exitedByWorker.set(n.workerId, n);

  const workers = state.workers
    .filter((w) => visibleIds.has(w.taskId))
    .sort((a, b) => b.startedAt - a.startedAt)
    .slice(0, WIRE_WORKERS_MAX)
    .map((w) => workerWire(w, input.running(w.sessionId), exitedByWorker.get(w.sessionId)));

  const lead = state.lead;
  const since = lead
    ? lead.status === "paused" ? lead.pausedAt
      : lead.status === "stopped" ? lead.stoppedAt
      : lead.status === "closed" ? lead.closedAt
      : undefined
    : undefined;
  const leadUp =
    lead !== null &&
    lead.status === "running" &&
    input.running(lead.sessionId) &&
    !(lead.unavailable && lead.unavailable.wokenAt === undefined);

  const freshAt = lead ? freshStartedAt(lead) : undefined;

  return fitFrame({
    projectId,
    at: now,
    ...(input.storeWriteFailing ? { storeWriteFailing: true } : {}),
    lead: lead
      ? {
          sessionId: lead.sessionId, tool: lead.tool, status: lead.status, concurrency: lead.concurrency,
          slotsUsed: slotUsage(state).used,
          workerMode: lead.workerMode,
          cleanupAfterDays: lead.cleanupAfterDays,
          markDoneAfterDays: cleanupPeriodDays(state),
          quietPushes: lead.quietPushes ?? [],
          ...(since !== undefined ? { since } : {}),
          ...(lead.freshFrom ? { freshFrom: lead.freshFrom } : {}),
          ...(freshAt !== undefined ? { freshAt } : {}),
          ...(input.compacting ? { compacting: true } : {}),
        }
      : null,
    tasks,
    approvals: state.approvals
      .filter((a) => a.state === "open")
      .sort((a, b) => b.createdAt - a.createdAt)
      .slice(0, WIRE_APPROVALS_MAX)
      .map(approvalWire),
    needsYou: needsYouWire([...unresolved].sort((a, b) => b.since - a.since).slice(0, WIRE_NEEDS_YOU_MAX)),
    workers,
    // plan_ok texts are the bridge's rendering of a card, not something the owner said to the Lead.
    userMessages: state.userMessages.filter((m) => m.via !== "plan_ok").slice(-WIRE_USER_MESSAGES_MAX).map(userMessageWire),
    quiet,
    leadAnswers: leadAnswersWire(state, visibleIds, now),
    decisions: decisionsWire(state, visibleIds),
    todos: todosWire(state, leadUp),
    doneCount: input.doneCount,
  });
}

/** `get_task`: everything the light frame leaves out, minus the bridge-only ring. */
export function buildLeadTaskDetail(state: LeadStoreState, taskId: string): LeadTaskDetail {
  const task = state.tasks.find((t) => t.id === taskId);
  if (!task) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${taskId}. Call get_state to see the current ids.`);
  const { history: _h, historyDropped: _d, stall: _s, earlierTaskIds: _e, handOver, ...rest } = task;
  return { ...rest, ...handOverWire(handOver) };
}
