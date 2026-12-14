// A worker's question to the user. It becomes a needs-you card the user answers
// from any screen; the card is withdrawn when the agent retracts the question
// or the user answers inside the session itself. Every open/resolved decision
// runs inside a mutate callback: ctx.mutate is a FIFO lock per project, and
// that order is what settles a card answer racing an in-session one.

import {
  LeadRefusal,
  QUESTION_DESCRIPTION_MAX,
  QUESTION_LABEL_MAX,
  QUESTION_OPTIONS_MAX,
  QUESTION_OPTION_ID_MAX,
  QUESTION_PROMPT_MAX,
  type LeadNeedsYou,
  type LeadStoreState,
  type LeadWorkerQuestion,
  type WorkerQuestionInfo,
} from "../contracts";
import type { LeadCtx } from "../service";
import { renderWorkerQuestion, renderWorkerQuestionAnswered } from "../templates";
import { hist, isFinished, openNeedsYou, raiseNeedsYou, resolveNeedsYou, type Result } from "./tasks";

const HISTORY_TEXT_MAX = 200;

const answerKey = (sessionId: string, questionId: string): string => `${sessionId}\0${questionId}`;

const oneLine = (s: string): string => s.replace(/\s+/g, " ").trim();

const isOpenQuestionOf = (n: LeadNeedsYou, sessionId: string): boolean =>
  n.resolvedAt === undefined && n.kind === "worker_question" && n.workerId === sessionId;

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
  const titles = await ctx.mutate((d) => withdrawWorkerQuestionRows(ctx, d, ctx.now(), sessionId, why));
  for (const t of titles) ctx.event("worker_question_closed", { t });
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

export function onWorkerQuestion(ctx: LeadCtx, sessionId: string, info: WorkerQuestionInfo): void {
  const state = ctx.read();
  const worker = state.workers.find((w) => w.sessionId === sessionId);
  const task = worker ? state.tasks.find((t) => t.id === worker.taskId) : undefined;
  if (!worker || worker.gone || !task || isFinished(task)) return;

  const question = storedQuestion(info);
  void ctx
    .mutate((d) => {
      const sameId = d.needsYou.filter((n) => isOpenQuestionOf(n, sessionId) && n.question?.questionId === question.questionId);
      if (sameId.some((n) => ctx.questionRuns.get(n.id) === info.runId)) return false;
      const t = d.tasks.find((x) => x.id === task.id);
      if (!t || isFinished(t)) return false;
      const at = ctx.now();
      // The same id from a later run is a new question; the card left from the earlier run can no longer be answered.
      if (sameId.length > 0) {
        for (const n of sameId) {
          n.resolvedAt = at;
          ctx.questionRuns.delete(n.id);
        }
        hist(t, at, "question_withdrawn", "Withdrawn: the agent was restarted.");
      }
      const row = raiseNeedsYou(d, at, {
        taskId: t.id,
        ...(worker.goalIds[0] ? { goalId: worker.goalIds[0] } : {}),
        kind: "worker_question",
        workerId: sessionId,
        question,
      });
      if (info.runId !== undefined) ctx.questionRuns.set(row.id, info.runId);
      hist(t, at, "question_asked", `Agent asked: ${oneLine(question.prompt)}`.slice(0, HISTORY_TEXT_MAX));
      return true;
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
        }),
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
        ctx.questionRuns.delete(row.id);
        const t = row.taskId ? d.tasks.find((x) => x.id === row.taskId) : undefined;
        const shown = describeAnswer(row.question, answer);
        if (t) {
          hist(
            t,
            at,
            "question_answered",
            row.question.isSecret
              ? "Answered in its own session (answer hidden)"
              : `Answered in its own session: ${oneLine(shown)}`,
          );
        }
        return { question: row.question, taskTitle: t?.title ?? "", shown };
      } finally {
        ctx.answeredInSession.delete(key);
      }
    })
    .then((done) => {
      if (!done) return;
      ctx.queueLead(
        "lead-report",
        renderWorkerQuestionAnswered({
          taskTitle: done.taskTitle,
          prompt: done.question.prompt,
          answerText: done.shown,
          isSecret: done.question.isSecret === true,
          via: "session",
        }),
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
      return t?.title;
    })
    .then((title) => {
      if (title !== undefined) ctx.event("worker_question_withdrawn", { t: title });
    })
    .catch((err) => ctx.deps.reportError(err, "lead:onWorkerQuestionRetracted"));
}

export async function answerWorkerQuestion(
  ctx: LeadCtx,
  ny: LeadNeedsYou,
  input: { text?: string; optionIds?: string[] },
): Promise<Result> {
  const q = ny.question;
  const workerId = ny.workerId;
  if (!q || !workerId) throw new LeadRefusal("INVALID_ARGUMENT", "That is not a question from an agent.");
  const { text, optionIds } = input;
  if (text !== undefined && optionIds !== undefined) {
    throw new LeadRefusal("INVALID_ARGUMENT", "Answer with an option or with text, not both.");
  }

  let value: string | string[];
  if (q.kind === "text") {
    if (optionIds !== undefined) throw new LeadRefusal("INVALID_ARGUMENT", "This question takes a written answer.");
    if (text === undefined || text.trim().length === 0) throw new LeadRefusal("INVALID_ARGUMENT", "Write an answer.");
    value = text;
  } else if (optionIds !== undefined) {
    const known = new Set((q.options ?? []).map((o) => o.id));
    if (optionIds.some((id) => !known.has(id)) || new Set(optionIds).size !== optionIds.length) {
      throw new LeadRefusal("INVALID_ARGUMENT", "That is not one of the options.");
    }
    if (q.kind === "single_select") {
      if (optionIds.length !== 1) throw new LeadRefusal("INVALID_ARGUMENT", "Pick exactly one option.");
      value = optionIds[0]!;
    } else {
      value = [...optionIds];
    }
  } else {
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
    value = text;
  }

  const key = answerKey(workerId, q.questionId);
  const shown = describeAnswer(q, value);
  const done = await ctx.mutate((d) => {
    const row = d.needsYou.find((n) => n.id === ny.id);
    if (!row || row.resolvedAt !== undefined || ctx.answeredInSession.has(key)) {
      throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: "resolved" });
    }
    const at = ctx.now();
    resolveNeedsYou(d, at, (n) => n.id === ny.id);
    const t = row.taskId ? d.tasks.find((x) => x.id === row.taskId) : undefined;
    // The agent was restarted since it asked, and a new run may already ask
    // something else under the same id; the answer must not reach that one.
    if (!askedByLiveRun(ctx, row)) {
      ctx.questionRuns.delete(row.id);
      if (t) hist(t, at, "question_withdrawn", "Withdrawn: the agent was restarted.");
      return undefined;
    }
    ctx.questionRuns.delete(row.id);
    if (t) {
      hist(
        t,
        at,
        "question_answered",
        q.isSecret ? "Answered on the card (answer hidden)" : `Answered on the card: ${oneLine(shown)}`,
      );
    }
    return { taskTitle: t?.title ?? "" };
  });
  if (!done) throw new LeadRefusal("ALREADY_ANSWERED", "The agent no longer waits for this answer.", { state: "withdrawn" });

  ctx.deps.answerQuestion(workerId, q.questionId, value);
  ctx.queueLead(
    "lead-report",
    renderWorkerQuestionAnswered({
      taskTitle: done.taskTitle,
      prompt: q.prompt,
      answerText: shown,
      isSecret: q.isSecret === true,
      via: "card",
    }),
  );
  return {};
}
