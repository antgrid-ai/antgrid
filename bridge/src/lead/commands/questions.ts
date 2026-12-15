// A worker's question to the user. It becomes a needs-you card the user answers
// from any screen; the card is withdrawn when the agent retracts the question
// or the user answers inside the session itself. A question first waits for
// the Lead, which may answer it from what the user already said or forward it
// with a plain rewrite; the user can always take it. Every open/resolved
// decision runs inside a mutate callback: ctx.mutate is a FIFO lock per
// project, and that order is what settles a card answer racing an in-session
// one, or the Lead's answer.

import {
  LEAD_ANSWER_REASON_MAX,
  LeadRefusal,
  QUESTION_DESCRIPTION_MAX,
  QUESTION_LABEL_MAX,
  QUESTION_OPTIONS_MAX,
  QUESTION_OPTION_ID_MAX,
  QUESTION_PROMPT_MAX,
  USER_TEXT_MAX,
  authorizes,
  citesTask,
  type LeadNeedsYou,
  type LeadPlainQuestion,
  type LeadQuestionAnswer,
  type LeadStoreState,
  type LeadWorkerQuestion,
  type WorkerQuestionInfo,
} from "../contracts";
import { liveDecisionsFor } from "../decisions";
import { classifyDestructive } from "../../safety/destructive-floor";
import { checkLineShape } from "../../safety/reply-shape";
import type { LeadCtx } from "../service";
import { renderWorkerQuestion, renderWorkerQuestionAnswered, renderYourCall } from "../templates";
import {
  hist,
  isFinished,
  messageById,
  openNeedsYou,
  quoteIn,
  raiseNeedsYou,
  requireUser,
  resolveNeedsYou,
  type Actor,
  type Result,
} from "./tasks";
import { recordAnswerForUser } from "./user-text";
import { gateLeadAnswer } from "./workers";

const HISTORY_TEXT_MAX = 200;

type HandedReason = NonNullable<LeadNeedsYou["handedReason"]>;
type AgentAnswer = { options: number[] } | { text: string };

const answerKey = (sessionId: string, questionId: string): string => `${sessionId}\0${questionId}`;

const oneLine = (s: string): string => s.replace(/\s+/g, " ").trim();

const isOpenQuestionOf = (n: LeadNeedsYou, sessionId: string): boolean =>
  n.resolvedAt === undefined && n.kind === "worker_question" && n.workerId === sessionId;

const isHeld = (n: LeadNeedsYou): boolean => n.resolvedAt === undefined && n.kind === "worker_question" && n.waitsOn === "lead";

/** A row whose recorded run is no longer the worker's live run asks a driver that is gone. */
function askedByLiveRun(ctx: LeadCtx, n: LeadNeedsYou): boolean {
  const run = ctx.questionRuns.get(n.id);
  return run === undefined || (n.workerId !== undefined && ctx.deps.sessions.isLiveRun(n.workerId, run));
}

/** The open card for a question of the worker's live run; a stale card with the same id never matches. */
const openQuestionRow = (
  ctx: LeadCtx,
  state: { needsYou: LeadNeedsYou[] },
  sessionId: string,
  questionId: string,
): LeadNeedsYou | undefined =>
  state.needsYou.find(
    (n) => isOpenQuestionOf(n, sessionId) && n.question?.questionId === questionId && askedByLiveRun(ctx, n),
  );

/** Inside a mutate: closes every open question card of the worker, with the
 *  reason in each task's history. Returns the titles of the tasks it touched. */
export function withdrawWorkerQuestionRows(
  ctx: LeadCtx,
  d: LeadStoreState,
  at: number,
  sessionId: string,
  why: string,
): string[] {
  const titles: string[] = [];
  for (const n of d.needsYou) {
    if (!isOpenQuestionOf(n, sessionId)) continue;
    n.resolvedAt = at;
    ctx.questionRuns.delete(n.id);
    const t = n.taskId ? d.tasks.find((x) => x.id === n.taskId) : undefined;
    if (t && !titles.includes(t.title)) {
      hist(t, at, "question_withdrawn", `Withdrawn: ${why}.`);
      titles.push(t.title);
    }
  }
  return titles;
}

/** A worker's driver ended, so nothing is left to take an answer: its cards go,
 *  the user sees why in the history, and the Lead is told. */
export async function withdrawStoppedWorkerQuestions(ctx: LeadCtx, sessionId: string, why: string): Promise<void> {
  // Every write notifies the app, so a stop with no open question writes nothing.
  if (!openNeedsYou(ctx.read(), (n) => isOpenQuestionOf(n, sessionId))) return;
  const closed = await ctx.mutate((d) => {
    const taskIds = [...new Set(d.needsYou.filter((n) => isOpenQuestionOf(n, sessionId)).flatMap((n) => (n.taskId ? [n.taskId] : [])))];
    withdrawWorkerQuestionRows(ctx, d, ctx.now(), sessionId, why);
    return taskIds.flatMap((id) => {
      const t = d.tasks.find((x) => x.id === id);
      return t ? [{ id, title: t.title }] : [];
    });
  });
  for (const c of closed) ctx.event("worker_question_closed", { t: c.title }, [c.id]);
}

/** Clipped here and never on parse: a store that fails its parse is unreadable. */
function storedQuestion(info: WorkerQuestionInfo): LeadWorkerQuestion {
  const out: LeadWorkerQuestion = {
    questionId: info.questionId,
    kind: info.kind,
    prompt: info.prompt.slice(0, QUESTION_PROMPT_MAX),
    ...(info.isSecret ? { isSecret: true } : {}),
  };
  if (info.options) {
    // An id is never clipped: a clipped id would answer a different option.
    const usable = info.options.filter((o) => o.id.length > 0 && o.id.length <= QUESTION_OPTION_ID_MAX);
    const kept = usable.slice(0, QUESTION_OPTIONS_MAX);
    out.options = kept.map((o) => ({
      id: o.id,
      label: o.label.slice(0, QUESTION_LABEL_MAX),
      ...(o.description !== undefined ? { description: o.description.slice(0, QUESTION_DESCRIPTION_MAX) } : {}),
    }));
    const more = info.options.length - kept.length;
    if (more > 0) out.more = more;
  }
  return out;
}

/** The answer as shown to the user and the Lead: option ids read as their labels. */
function describeAnswer(q: LeadWorkerQuestion, answer: string | string[]): string {
  const labelOf = (v: string): string => q.options?.find((o) => o.id === v)?.label ?? v;
  return Array.isArray(answer) ? answer.map(labelOf).join(", ") : labelOf(answer);
}

/** Everything a question says to the user, for the safety floor. */
const questionProbe = (q: LeadWorkerQuestion): string =>
  [q.prompt, ...(q.options ?? []).flatMap((o) => [o.label, o.description ?? ""])].join("\n");

function floorHit(text: string, checkoutPath: string): boolean {
  const f = classifyDestructive(text, checkoutPath);
  return f.hard.length > 0 || f.warnings.length > 0;
}

const checkoutOf = (ctx: LeadCtx, workerId: string | undefined): string =>
  ctx.read().workers.find((w) => w.sessionId === workerId)?.profile.checkoutPath ?? ctx.projectPath;

const HANDED_TEXT: Record<Exclude<HandedReason, "forwarded">, string> = {
  lead_passed: "Sent to you: the lead did not answer.",
  user_opened: "Sent to you: you opened it.",
  lead_unavailable: "Sent to you: the lead is not running.",
  user_in_control: "Sent to you: you took over the agent.",
  secret: "Sent to you: it asks for something private.",
  sensitive: "Sent to you: it touches something risky.",
  flagged: "Sent to you: the lead's answer needed your say.",
  task_held: "Sent to you: the task is on hold.",
};

/** Inside a mutate: a held question becomes the user's. False when it was not held. */
export function handQuestionToUser(
  _ctx: LeadCtx,
  d: LeadStoreState,
  at: number,
  row: LeadNeedsYou,
  reason: HandedReason,
): boolean {
  if (!isHeld(row)) return false;
  row.waitsOn = "user";
  row.handedReason = reason;
  const t = row.taskId ? d.tasks.find((x) => x.id === row.taskId) : undefined;
  if (t) {
    const text =
      reason === "forwarded"
        ? `Sent to you: ${oneLine(row.plain?.prompt ?? row.question?.prompt ?? "")}`
        : HANDED_TEXT[reason];
    hist(t, at, "question_to_user", text.slice(0, HISTORY_TEXT_MAX));
  }
  return true;
}

/** Inside a mutate: every held question that matches goes to the user. Returns the row ids it handed over. */
export function handHeldQuestionsToUser(
  ctx: LeadCtx,
  d: LeadStoreState,
  at: number,
  pred: (n: LeadNeedsYou) => boolean,
  reason: HandedReason,
): string[] {
  const ids: string[] = [];
  for (const n of d.needsYou) {
    if (isHeld(n) && pred(n) && handQuestionToUser(ctx, d, at, n, reason)) ids.push(n.id);
  }
  return ids;
}

export function onWorkerQuestion(ctx: LeadCtx, sessionId: string, info: WorkerQuestionInfo): void {
  const state = ctx.read();
  const worker = state.workers.find((w) => w.sessionId === sessionId);
  const task = worker ? state.tasks.find((t) => t.id === worker.taskId) : undefined;
  if (!worker || worker.gone || !task || isFinished(task)) return;

  const question = storedQuestion(info);
  void ctx
    .mutate((d) => {
      const sameId = d.needsYou.filter((n) => isOpenQuestionOf(n, sessionId) && n.question?.questionId === question.questionId);
      if (sameId.some((n) => ctx.questionRuns.get(n.id) === info.runId)) return undefined;
      const t = d.tasks.find((x) => x.id === task.id);
      const w = d.workers.find((x) => x.sessionId === sessionId);
      if (!t || isFinished(t) || !w) return undefined;
      const at = ctx.now();
      // The same id from a later run is a new question; the card left from the earlier run can no longer be answered.
      if (sameId.length > 0) {
        for (const n of sameId) {
          n.resolvedAt = at;
          ctx.questionRuns.delete(n.id);
        }
        hist(t, at, "question_withdrawn", "Withdrawn: the agent was restarted.");
      }
      // A secret is never shown to the Lead's judgement, and a risky one is the user's to settle.
      const direct: HandedReason | undefined = question.isSecret
        ? "secret"
        : floorHit(questionProbe(question), w.profile.checkoutPath)
          ? "sensitive"
          : !ctx.leadAvailable()
            ? "lead_unavailable"
            : t.hold
              ? "task_held"
              : w.inControl
                ? "user_in_control"
                : undefined;
      const row = raiseNeedsYou(d, at, {
        taskId: t.id,
        ...(w.goalIds[0] ? { goalId: w.goalIds[0] } : {}),
        kind: "worker_question",
        workerId: sessionId,
        question,
        waitsOn: direct ? "user" : "lead",
        ...(direct ? { handedReason: direct } : {}),
      });
      if (info.runId !== undefined) ctx.questionRuns.set(row.id, info.runId);
      hist(t, at, "question_asked", `Agent asked: ${oneLine(question.prompt)}`.slice(0, HISTORY_TEXT_MAX));
      return { id: row.id, held: !direct };
    })
    .then((raised) => {
      if (!raised) return;
      ctx.queueLead(
        "lead-report",
        renderWorkerQuestion({
          taskTitle: task.title,
          prompt: question.prompt,
          ...(question.options ? { options: question.options } : {}),
          ...(question.more ? { more: question.more } : {}),
          needsYouId: raised.id,
          waitsOn: raised.held ? "lead" : "user",
        }),
        [task.id],
        raised.held ? [raised.id] : [],
      );
    })
    .catch((err) => ctx.deps.reportError(err, "lead:onWorkerQuestion"));
}

/** The user answered inside the agent's own session. */
export function onWorkerQuestionAnsweredInSession(
  ctx: LeadCtx,
  sessionId: string,
  questionId: string,
  answer: string | string[],
): void {
  // Set before the retraction the agent emits in the same breath can be seen.
  const key = answerKey(sessionId, questionId);
  ctx.answeredInSession.add(key);
  void ctx
    .mutate((d) => {
      try {
        const row = openQuestionRow(ctx, d, sessionId, questionId);
        if (!row?.question) return undefined;
        const at = ctx.now();
        row.resolvedAt = at;
        row.answeredBy = "session";
        ctx.questionRuns.delete(row.id);
        const t = row.taskId ? d.tasks.find((x) => x.id === row.taskId) : undefined;
        const shown = describeAnswer(row.question, answer);
        const secret = row.question.isSecret === true;
        // The words are the owner's own, so a later decision may quote them; a secret is kept out of every record.
        const messageId = secret || shown.trim().length === 0 ? undefined : recordAnswerForUser("user", d, at, shown.slice(0, USER_TEXT_MAX), row.taskId);
        if (t) {
          hist(
            t,
            at,
            "question_answered",
            secret ? "Answered in its own session (answer hidden)" : `Answered in its own session: ${oneLine(shown)}`,
          );
        }
        return { question: row.question, taskTitle: t?.title ?? "", taskId: t?.id, shown, messageId };
      } finally {
        ctx.answeredInSession.delete(key);
      }
    })
    .then((done) => {
      if (!done?.taskId) return;
      ctx.queueLead(
        "lead-report",
        renderWorkerQuestionAnswered({
          taskTitle: done.taskTitle,
          prompt: done.question.prompt,
          answerText: done.shown,
          isSecret: done.question.isSecret === true,
          via: "session",
          ...(done.messageId ? { messageId: done.messageId } : {}),
        }),
        [done.taskId],
      );
    })
    .catch((err) => ctx.deps.reportError(err, "lead:onWorkerQuestionAnsweredInSession"));
}

/** The agent withdrew the question itself. */
export function onWorkerQuestionRetracted(ctx: LeadCtx, sessionId: string, questionId: string): void {
  void ctx
    .mutate((d) => {
      // Already resolved by the card, the session, a cancel or a close: nothing to withdraw.
      const row = openQuestionRow(ctx, d, sessionId, questionId);
      if (!row) return undefined;
      const at = ctx.now();
      row.resolvedAt = at;
      ctx.questionRuns.delete(row.id);
      const t = row.taskId ? d.tasks.find((x) => x.id === row.taskId) : undefined;
      if (t) hist(t, at, "question_withdrawn", "The agent withdrew its question.");
      return t ? { title: t.title, id: t.id } : undefined;
    })
    .then((t) => {
      if (t) ctx.event("worker_question_withdrawn", { t: t.title }, [t.id]);
    })
    .catch((err) => ctx.deps.reportError(err, "lead:onWorkerQuestionRetracted"));
}

/** The answer the agent receives, checked against the question as stored. The
 *  owner's card and the Lead's tool share it so neither can send what the
 *  other could not. */
function validateAnswerValue(q: LeadWorkerQuestion, input: { text?: string; optionIds?: string[] }): string | string[] {
  const { text, optionIds } = input;
  if (text !== undefined && optionIds !== undefined) {
    throw new LeadRefusal("INVALID_ARGUMENT", "Answer with an option or with text, not both.");
  }
  if (q.kind === "text") {
    if (optionIds !== undefined) throw new LeadRefusal("INVALID_ARGUMENT", "This question takes a written answer.");
    if (text === undefined || text.trim().length === 0) throw new LeadRefusal("INVALID_ARGUMENT", "Write an answer.");
    return text;
  }
  if (optionIds !== undefined) {
    const known = new Set((q.options ?? []).map((o) => o.id));
    if (optionIds.some((id) => !known.has(id)) || new Set(optionIds).size !== optionIds.length) {
      throw new LeadRefusal("INVALID_ARGUMENT", "That is not one of the options.");
    }
    if (q.kind === "single_select") {
      if (optionIds.length !== 1) throw new LeadRefusal("INVALID_ARGUMENT", "Pick exactly one option.");
      return optionIds[0]!;
    }
    return [...optionIds];
  }
  if (text === undefined || text.trim().length === 0) throw new LeadRefusal("INVALID_ARGUMENT", "Pick an option or write an answer.");
  const options = q.options ?? [];
  // The same predicate as the adapter's own translation: an index-numbered
  // answer would silently pick an option the user never chose. The adapter
  // counts every option it offered, including those cut from the card.
  const n = Number(text);
  const offered = options.length + (q.more ?? 0);
  if (options.length > 0 && options.every((o, i) => o.id === String(i)) && Number.isInteger(n) && n >= 0 && n < offered) {
    throw new LeadRefusal("ANSWER_IS_OPTION_NUMBER", "Pick that option on the card instead of typing its number.");
  }
  return text;
}

/** Inside a mutate that has just resolved the row: false when the card belongs to an agent run that is gone. */
function stillAsked(ctx: LeadCtx, d: LeadStoreState, at: number, row: LeadNeedsYou): boolean {
  if (askedByLiveRun(ctx, row)) return true;
  // The agent was restarted since it asked, and a new run may already ask
  // something else under the same id; the answer must not reach that one.
  ctx.questionRuns.delete(row.id);
  const t = row.taskId ? d.tasks.find((x) => x.id === row.taskId) : undefined;
  if (t) hist(t, at, "question_withdrawn", "Withdrawn: the agent was restarted.");
  return false;
}

// ---------------------------------------------------------------------------
// The Lead's two tools
// ---------------------------------------------------------------------------

type AgentBasisInput =
  | { kind: "user_words"; userMessageId: string; quote: string }
  | { kind: "goal"; goalId: string }
  | { kind: "decision"; decisionId: string };

function leadOnly(actor: Actor): void {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead answers or forwards an agent's question.");
}

/** The held row a Lead tool may act on, with the refusal for every other state. */
function heldRowFor(ctx: LeadCtx, state: LeadStoreState, id: string): LeadNeedsYou {
  const row = state.needsYou.find((n) => n.id === id && n.kind === "worker_question");
  if (!row?.question || !row.workerId) throw new LeadRefusal("UNKNOWN_QUESTION", "There is no agent question with that id.");
  if (row.resolvedAt !== undefined) throw new LeadRefusal("ALREADY_ANSWERED", "That question was already answered.");
  if (row.question.isSecret) throw new LeadRefusal("QUESTION_SECRET", "That question asks for something private; only the user answers it.");
  if (row.waitsOn !== "lead") throw new LeadRefusal("QUESTION_WITH_USER", "That question is with the user now.");
  if (ctx.answeredInSession.has(answerKey(row.workerId, row.question.questionId))) {
    throw new LeadRefusal("ALREADY_ANSWERED", "That question was just answered in the agent's own session.");
  }
  return row;
}

async function handOver(ctx: LeadCtx, rowId: string, reason: HandedReason): Promise<void> {
  await ctx.mutate((d) => {
    const row = d.needsYou.find((n) => n.id === rowId);
    if (row) handQuestionToUser(ctx, d, ctx.now(), row, reason);
  });
}

/** A question whose agent the user is driving, or whose task is on hold, is the user's and not the Lead's. */
async function requireLeadMayDecide(ctx: LeadCtx, row: LeadNeedsYou): Promise<void> {
  const state = ctx.read();
  const worker = state.workers.find((w) => w.sessionId === row.workerId);
  const task = row.taskId ? state.tasks.find((t) => t.id === row.taskId) : undefined;
  if (!worker || worker.gone || !task || isFinished(task)) throw new LeadRefusal("WORKER_GONE", "That agent is gone.");
  const reason: HandedReason | undefined = worker.inControl ? "user_in_control" : task.hold ? "task_held" : undefined;
  if (reason) {
    await handOver(ctx, row.id, reason);
    throw new LeadRefusal("QUESTION_WITH_USER", "That question is with the user now.");
  }
}

/** The report's 1-based option numbers become the agent's own option ids, or its text. */
function toAgentValue(q: LeadWorkerQuestion, a: AgentAnswer): string | string[] {
  if (!("options" in a)) return validateAnswerValue(q, { text: a.text });
  if (q.kind === "text") throw new LeadRefusal("INVALID_ARGUMENT", "This question takes a written answer.");
  const options = q.options ?? [];
  const ids = a.options.map((n) => {
    const o = options[n - 1];
    if (!o) throw new LeadRefusal("NOT_AN_OPTION", `There is no option ${n} in that question.`);
    return o.id;
  });
  return validateAnswerValue(q, { optionIds: ids });
}

export async function answerAgentQuestionTool(
  ctx: LeadCtx,
  actor: Actor,
  i: { needsYouId: string; answer: AgentAnswer | { yourCall: true }; reason: string; basis?: AgentBasisInput },
): Promise<Result> {
  leadOnly(actor);
  const row = heldRowFor(ctx, ctx.read(), i.needsYouId);
  await requireLeadMayDecide(ctx, row);
  const q = row.question!;
  const workerId = row.workerId!;

  let value: string | string[];
  let basis: NonNullable<LeadNeedsYou["leadAnswer"]>["basis"];
  let basisText: string | undefined;
  if ("yourCall" in i.answer) {
    if (i.basis !== undefined) throw new LeadRefusal("INVALID_ARGUMENT", "An answer left to the agent's own call cites no basis.");
    value = renderYourCall(liveDecisionsFor(ctx.read(), row.taskId ?? "").map((d) => d.text));
    basis = { kind: "your_call" };
  } else {
    const b = i.basis;
    if (b === undefined) {
      throw new LeadRefusal("INVALID_ARGUMENT", "Cite the basis: the user's words, a goal of this task, or a recorded decision.");
    }
    value = toAgentValue(q, i.answer);
    const state = ctx.read();
    if (b.kind === "user_words") {
      const m = messageById(state, b.userMessageId);
      if (!row.taskId || !citesTask(m, row.taskId) || !authorizes(m)) {
        throw new LeadRefusal("MESSAGE_NOT_BOUND", "That message is not the user's word for this task.");
      }
      if (!quoteIn(b.quote, m.text)) {
        throw new LeadRefusal("QUOTE_NOT_FOUND", "That quote is not in the user's message. Copy it verbatim.");
      }
      basis = { kind: "user_words", at: m.at };
      basisText = "from your words";
    } else if (b.kind === "goal") {
      const goal = state.tasks.find((t) => t.id === row.taskId)?.goals.find((g) => g.id === b.goalId && g.state !== "dropped");
      if (!goal) throw new LeadRefusal("NOT_SETTLED", "That goal is not one of this task's goals, so it does not settle the question.");
      basis = { kind: "goal", goalTitle: goal.title.slice(0, 200) };
      basisText = `from goal "${goal.title}"`;
    } else {
      const dec = state.decisions.find(
        (x) => x.id === b.decisionId && x.state === "live" && (x.scope === "project" || x.taskId === row.taskId),
      );
      if (!dec) throw new LeadRefusal("NOT_SETTLED", "That decision is not in force for this task, so it does not settle the question.");
      basis = { kind: "decision", at: dec.at };
      basisText = "from your decision";
    }
  }

  const agentText = Array.isArray(value) ? describeAnswer(q, value) : value;
  try {
    if (floorHit(questionProbe(q), checkoutOf(ctx, workerId))) {
      throw new LeadRefusal("ANSWER_NEEDS_USER", "That question touches something the user must decide.");
    }
    gateLeadAnswer(ctx, row, agentText);
  } catch (err) {
    if (err instanceof LeadRefusal && (err.code === "ANSWER_NEEDS_USER" || err.code === "RUNAWAY")) {
      await handOver(ctx, row.id, "flagged");
    }
    throw err;
  }

  const summary = basisText === undefined ? "its call" : oneLine(describeAnswer(q, value)).slice(0, 200) || "its call";
  const done = await ctx.mutate((d) => {
    const r = d.needsYou.find((n) => n.id === row.id);
    if (!r || r.resolvedAt !== undefined) throw new LeadRefusal("ALREADY_ANSWERED", "That question was already answered.");
    if (r.waitsOn !== "lead") throw new LeadRefusal("QUESTION_WITH_USER", "That question is with the user now.");
    if (ctx.answeredInSession.has(answerKey(workerId, q.questionId))) {
      throw new LeadRefusal("ALREADY_ANSWERED", "That question was just answered in the agent's own session.");
    }
    const at = ctx.now();
    resolveNeedsYou(d, at, (n) => n.id === r.id);
    if (!stillAsked(ctx, d, at, r)) return false;
    ctx.questionRuns.delete(r.id);
    r.answeredBy = "lead";
    r.leadAnswer = { summary, reason: i.reason.slice(0, LEAD_ANSWER_REASON_MAX), basis };
    const t = r.taskId ? d.tasks.find((x) => x.id === r.taskId) : undefined;
    if (t) {
      hist(
        t,
        at,
        "question_answered_by_lead",
        basisText === undefined ? "Answered by the lead: the agent's call" : `Answered by the lead: ${summary}, ${basisText}`,
      );
    }
    return true;
  });
  if (!done) throw new LeadRefusal("WORKER_GONE", "The agent no longer waits for this answer.");

  ctx.deps.answerQuestion(workerId, q.questionId, value);
  if (row.taskId) ctx.runaway.recordAutoReply(row.taskId, workerId, agentText);
  return { answered: true };
}

/** The Lead's rewrite, mapped onto the agent's own option ids. */
function mapPlain(
  q: LeadWorkerQuestion,
  plain: { prompt: string; options: { label: string; detail?: string; answer: AgentAnswer }[]; recommended: number },
): LeadPlainQuestion {
  if (plain.recommended >= plain.options.length) throw new LeadRefusal("INVALID_ARGUMENT", "recommended must name one of the options.");
  return {
    prompt: plain.prompt,
    recommended: plain.recommended,
    options: plain.options.map((o) => {
      const value = toAgentValue(q, o.answer);
      const answer: LeadQuestionAnswer = "options" in o.answer ? { optionIds: Array.isArray(value) ? value : [value] } : { text: value as string };
      return { label: o.label, ...(o.detail !== undefined ? { detail: o.detail } : {}), answer };
    }),
  };
}

export async function forwardAgentQuestionTool(
  ctx: LeadCtx,
  actor: Actor,
  i: {
    needsYouId: string;
    plain?: { prompt: string; options: { label: string; detail?: string; answer: AgentAnswer }[]; recommended: number };
  },
): Promise<Result> {
  leadOnly(actor);
  const row = heldRowFor(ctx, ctx.read(), i.needsYouId);
  await requireLeadMayDecide(ctx, row);

  let plain: LeadPlainQuestion | undefined;
  let why: string | undefined;
  if (i.plain) {
    plain = mapPlain(row.question!, i.plain);
    const shown = [plain.prompt, ...plain.options.flatMap((o) => [o.label, o.detail ?? ""])].filter((s) => s.trim().length > 0);
    // The rewrite reaches the user in place of the agent's own words, so whatever the line check
    // or the floor would stop on its way to an agent drops it and the original is shown instead.
    if (shown.some((s) => !checkLineShape(s).ok) || floorHit(shown.join("\n"), checkoutOf(ctx, row.workerId))) {
      plain = undefined;
      why = "The rewrite was left out because it contained text Antgrid does not pass on; the user sees the agent's own question.";
    }
  }

  await ctx.mutate((d) => {
    const r = d.needsYou.find((n) => n.id === row.id);
    if (!r || r.resolvedAt !== undefined) throw new LeadRefusal("ALREADY_ANSWERED", "That question was already answered.");
    if (r.waitsOn !== "lead") throw new LeadRefusal("QUESTION_WITH_USER", "That question is with the user now.");
    if (plain) r.plain = plain;
    handQuestionToUser(ctx, d, ctx.now(), r, "forwarded");
  });
  return { forwarded: true, plain: plain !== undefined, ...(why ? { why } : {}) };
}

// ---------------------------------------------------------------------------
// The owner
// ---------------------------------------------------------------------------

/** The user opens a held question: it is theirs from this moment. */
export async function takeQuestion(ctx: LeadCtx, actor: Actor, ny: LeadNeedsYou): Promise<Result> {
  requireUser(actor, "take a question");
  const taken = await ctx.mutate((d) => {
    const row = d.needsYou.find((n) => n.id === ny.id && n.kind === "worker_question");
    if (!row) throw new LeadRefusal("UNKNOWN_QUESTION", "There is no agent question with that id.");
    if (row.resolvedAt !== undefined) throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: "resolved" });
    if (!handQuestionToUser(ctx, d, ctx.now(), row, "user_opened")) return undefined;
    const t = row.taskId ? d.tasks.find((x) => x.id === row.taskId) : undefined;
    return t ? { id: t.id, title: t.title } : undefined;
  });
  if (taken) ctx.event("question_taken_by_user", { t: taken.title }, [taken.id]);
  return {};
}

export async function answerWorkerQuestion(
  ctx: LeadCtx,
  actor: Actor,
  ny: LeadNeedsYou,
  input: { text?: string; optionIds?: string[]; plainOptionIndex?: number },
): Promise<Result> {
  requireUser(actor, "answer a question");
  const q = ny.question;
  const workerId = ny.workerId;
  if (!q || !workerId) throw new LeadRefusal("INVALID_ARGUMENT", "That is not a question from an agent.");

  let value: string | string[];
  let pickedLabel: string | undefined;
  if (input.plainOptionIndex !== undefined) {
    const plain = ctx.read().needsYou.find((n) => n.id === ny.id)?.plain;
    const pick = plain?.options[input.plainOptionIndex];
    if (!pick || input.text !== undefined || input.optionIds !== undefined) {
      throw new LeadRefusal("INVALID_ARGUMENT", "Pick one of the card's options, or answer in another way, not both.");
    }
    value = validateAnswerValue(q, "optionIds" in pick.answer ? { optionIds: pick.answer.optionIds } : { text: pick.answer.text });
    // The record keeps the words the owner was shown, not the agent's label for the same choice.
    pickedLabel = pick.label;
  } else {
    value = validateAnswerValue(q, input);
  }

  const key = answerKey(workerId, q.questionId);
  const shown = pickedLabel ?? describeAnswer(q, value);
  const done = await ctx.mutate((d) => {
    const row = d.needsYou.find((n) => n.id === ny.id);
    if (!row || row.resolvedAt !== undefined || ctx.answeredInSession.has(key)) {
      throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: "resolved" });
    }
    const wasHeld = isHeld(row);
    const at = ctx.now();
    resolveNeedsYou(d, at, (n) => n.id === ny.id);
    const t = row.taskId ? d.tasks.find((x) => x.id === row.taskId) : undefined;
    if (!stillAsked(ctx, d, at, row)) return undefined;
    row.answeredBy = "user";
    ctx.questionRuns.delete(row.id);
    if (t) {
      hist(t, at, "question_answered", q.isSecret ? "Answered on the card (answer hidden)" : `Answered on the card: ${oneLine(shown)}`);
    }
    // The owner's own words, so a decision may later quote them. A secret is written nowhere.
    const messageId = q.isSecret
      ? undefined
      : recordAnswerForUser(actor, d, at, (input.text ?? shown).slice(0, USER_TEXT_MAX), row.taskId);
    return { taskTitle: t?.title ?? "", taskId: t?.id, messageId, wasHeld };
  });
  if (!done) throw new LeadRefusal("ALREADY_ANSWERED", "The agent no longer waits for this answer.", { state: "withdrawn" });

  ctx.deps.answerQuestion(workerId, q.questionId, value);
  if (done.taskId) {
    if (done.wasHeld) ctx.event("question_taken_by_user", { t: done.taskTitle }, [done.taskId]);
    ctx.queueLead(
      "lead-report",
      renderWorkerQuestionAnswered({
        taskTitle: done.taskTitle,
        prompt: q.prompt,
        answerText: shown,
        isSecret: q.isSecret === true,
        via: "card",
        ...(done.messageId ? { messageId: done.messageId } : {}),
      }),
      [done.taskId],
    );
  }
  return {};
}
