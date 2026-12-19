// The Lead's own questions to the owner. A card lists one to three questions
// with options; the owner's pick is recorded as an owner message so a goal can
// quote a picked label; the question text, which the Lead wrote, is never a
// quotable source.

import {
  LeadRefusal,
  type LeadLeadQuestion,
  type LeadNeedsYou,
  type LeadStoreState,
} from "../contracts";
import type { LeadCtx } from "../service";
import { renderLeadUser } from "../templates";
import { setTriage } from "./triage";
import { findTask, hist, messageById, raiseNeedsYou, requireLeadOpen, requireUser, type Actor, type Result } from "./tasks";
import { recordLeadAnswer } from "./user-text";

const MAX_OPEN_CHAT_CARDS = 3;
const OPTION_IDS = ["a", "b", "c", "d"] as const;

const isLeadCard = (n: LeadNeedsYou): boolean => n.kind === "lead_question" && n.ask !== undefined;

type AskInput = {
  taskId?: string | null;
  aboutMessageIds: string[];
  questions: { text: string; options: { label: string; recommended?: true }[] }[];
};

export async function askUser(ctx: LeadCtx, actor: Actor, i: AskInput): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator asks the user.");
  i.questions.forEach((q, n) => {
    if (q.options.filter((o) => o.recommended).length !== 1) {
      throw new LeadRefusal("INVALID_ARGUMENT", `Question ${n + 1} needs exactly one recommended option.`);
    }
    const labels = q.options.map((o) => o.label.trim().toLowerCase());
    if (new Set(labels).size !== labels.length) {
      throw new LeadRefusal("INVALID_ARGUMENT", `Question ${n + 1} has two options with the same label.`);
    }
  });
  const taskId = i.taskId ?? null;
  if (taskId === null && i.aboutMessageIds.length === 0) {
    throw new LeadRefusal("INVALID_ARGUMENT", "Name the message the question is about, or the task.");
  }
  const out = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const about = [...new Set(i.aboutMessageIds)].map((id) => messageById(d, id));
    for (const m of about) {
      if ((m.via !== "chat" && m.via !== "add_to_task") || m.trimmed === true) {
        throw new LeadRefusal("INVALID_ARGUMENT", "A question can only be about a message the user typed in the chat.");
      }
    }
    if (taskId !== null) {
      // A done task may be asked how it ends; a cancelled or closed one has nothing left to decide.
      const task = findTask(d, taskId);
      if (task.state === "cancelled" || task.closedAt !== undefined) throw new LeadRefusal("TASK_FINISHED", "That task is finished.");
    }

    // Only an open card blocks a repeat: once the user has answered, a further
    // question about the same message may be exactly what the answer left unclear.
    for (const n of d.needsYou) {
      if (!isLeadCard(n) || n.resolvedAt !== undefined) continue;
      if (!about.some((m) => n.ask!.aboutMessageIds.includes(m.id))) continue;
      throw new LeadRefusal(
        "ALREADY_ASKED",
        "Your question about this message is still open. Wait for the answer; work that does not depend on it can go on.",
      );
    }
    const open = d.needsYou.filter((n) => n.resolvedAt === undefined && isLeadCard(n));
    if (taskId === null && open.filter((n) => n.taskId === null).length >= MAX_OPEN_CHAT_CARDS) {
      throw new LeadRefusal("ALREADY_ASKED", "Three questions are already waiting on the user. Wait for an answer.");
    }

    const ask: LeadLeadQuestion = {
      questions: i.questions.map((q, n) => ({
        id: `q${n + 1}`,
        text: q.text,
        options: q.options.map((o, k) => ({ id: OPTION_IDS[k]!, label: o.label, ...(o.recommended ? { recommended: true as const } : {}) })),
      })),
      aboutMessageIds: about.map((m) => m.id),
    };
    const at = ctx.now();
    const row = raiseNeedsYou(d, at, { taskId, kind: "lead_question", ask });
    for (const m of about) setTriage(d, m, "unclear", m.triage?.taskIds ?? [], undefined, at);
    if (taskId !== null) hist(findTask(d, taskId), at, "lead_question_asked", "The orchestrator asked the user a question.");
    return { needsYouId: row.id };
  });
  return out;
}

export async function withdrawLeadQuestion(
  ctx: LeadCtx,
  actor: Actor,
  i: { needsYouId: string; userMessageId: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator withdraws its own question.");
  return ctx.mutate((d) => {
    const row = d.needsYou.find((n) => n.id === i.needsYouId && isLeadCard(n));
    if (!row) throw new LeadRefusal("UNKNOWN_QUESTION", "There is no such question.");
    if (row.resolvedAt !== undefined) throw new LeadRefusal("ALREADY_ANSWERED", "That question is already settled.");
    const later = messageById(d, i.userMessageId);
    if ((later.via !== "chat" && later.via !== "add_to_task") || later.trimmed === true || later.at <= row.since) {
      throw new LeadRefusal("INVALID_ARGUMENT", "Cite a chat message the user wrote after the question was asked.");
    }
    const at = ctx.now();
    row.ask = { ...row.ask!, withdrawnBy: later.id };
    row.resolvedAt = at;
    const t = row.taskId ? d.tasks.find((x) => x.id === row.taskId) : undefined;
    if (t) hist(t, at, "lead_question_withdrawn", "The orchestrator withdrew its question.");
    return {};
  });
}

export async function answerLeadQuestion(
  ctx: LeadCtx,
  actor: Actor,
  a: { needsYouId: string; answers: { questionId: string; optionId?: string; text?: string }[] },
): Promise<Result> {
  requireUser(actor, "answer the orchestrator's question");
  const out = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const row = d.needsYou.find((n) => n.id === a.needsYouId && isLeadCard(n));
    if (!row) throw new LeadRefusal("UNKNOWN_QUESTION", "There is no such question.");
    if (row.resolvedAt !== undefined) throw new LeadRefusal("ALREADY_ANSWERED", "That question is already answered.");
    const ask = row.ask!;
    const ids = a.answers.map((x) => x.questionId);
    if (a.answers.length !== ask.questions.length || new Set(ids).size !== ids.length || ask.questions.some((q) => !ids.includes(q.id))) {
      throw new LeadRefusal("INVALID_ARGUMENT", "Answer every question exactly once.");
    }
    const at = ctx.now();
    // The answer binds to a done task too: it is how the user says how that task ends.
    const taskId = row.taskId !== null && d.tasks.some((t) => t.id === row.taskId && t.state !== "cancelled" && t.closedAt === undefined) ? row.taskId : null;
    const sent: { id: string; text: string; no: number; question: string }[] = [];
    const messageIds: string[] = [];
    for (const [no, q] of ask.questions.entries()) {
      const entry = a.answers.find((x) => x.questionId === q.id)!;
      const typed = entry.text?.trim() ?? "";
      if ((entry.optionId === undefined) === (typed === "")) {
        throw new LeadRefusal("INVALID_ARGUMENT", "Each answer is one option or some text.");
      }
      let text = typed;
      if (entry.optionId !== undefined) {
        const o = q.options.find((x) => x.id === entry.optionId);
        if (!o) throw new LeadRefusal("INVALID_ARGUMENT", `Question ${q.id} has no option ${entry.optionId}.`);
        text = o.label;
      }
      const id = recordLeadAnswer(d, at, { text, answerTo: { needsYouId: row.id, question: q.text }, taskId });
      messageIds.push(id);
      sent.push({ id, text, no: no + 1, question: q.text });
    }
    row.ask = { ...ask, answerMessageIds: messageIds };
    row.resolvedAt = at;
    const t = taskId ? d.tasks.find((x) => x.id === taskId) : undefined;
    if (t) hist(t, at, "lead_question_answered", "The user answered the orchestrator's question.");
    return { sent, title: t?.title, cardId: row.id };
  });
  for (const s of out.sent) {
    ctx.queueUser(
      s.id,
      renderLeadUser({ messageId: s.id, text: s.text, ...(out.title ? { taskTitle: out.title } : {}), clause: "answer", questionNo: s.no, cardId: out.cardId, question: s.question }),
    );
  }
  return {};
}

/** Closes the Lead's open cards for a task, or for every task when the Lead itself closes. */
export function resolveLeadQuestionsFor(d: LeadStoreState, at: number, taskId: string | "all"): void {
  for (const n of d.needsYou) {
    if (n.resolvedAt !== undefined || !isLeadCard(n)) continue;
    if (taskId === "all" || n.taskId === taskId) n.resolvedAt = at;
  }
}
