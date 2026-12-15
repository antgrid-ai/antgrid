// The only writers of the owner's text. Each one takes the draft of a store
// write already in progress, and every call site lives under commands/ so
// authorization-feed.test.ts can prove no tool argument reaches them. They check
// the actor inline instead of importing requireUser, which keeps this file a
// leaf that tasks.ts and every other command module can import.

import { randomUUID } from "node:crypto";
import { LeadRefusal, type LeadStoreState, type UserMessage } from "../contracts";
import { ring } from "../store";

function onlyUser(actor: "lead" | "user", what: string): void {
  if (actor !== "user") throw new LeadRefusal("NOT_THE_LEAD", `Only the user can ${what}.`);
}

export function recordUserText(
  draft: LeadStoreState,
  at: number,
  text: string,
  via: UserMessage["via"],
  taskId: string | null,
  binding: UserMessage["binding"],
  extra: Pick<UserMessage, "answerTo"> = {},
): string {
  const m: UserMessage = { id: randomUUID(), at, text, via, taskId, binding, ...extra };
  ring.userMessage(draft, m);
  return m.id;
}

/** The owner's answer to an agent's question. It records a choice, so it never authorizes. */
export function recordAnswerForUser(
  actor: "lead" | "user",
  draft: LeadStoreState,
  at: number,
  text: string,
  taskId: string | null,
): string {
  onlyUser(actor, "answer a question");
  return recordUserText(draft, at, text, "answer", taskId, taskId === null ? null : "explicit");
}

/** An answer on a card the Lead raised. The card shows each option in full, so a pick is as good as typed text. */
export function recordLeadAnswer(
  draft: LeadStoreState,
  at: number,
  a: { text: string; answerTo: NonNullable<UserMessage["answerTo"]>; taskId: string | null },
): string {
  return recordUserText(draft, at, a.text, "lead_answer", a.taskId, a.taskId === null ? null : "explicit", {
    answerTo: a.answerTo,
  });
}

export function recordTapForUser(
  actor: "lead" | "user",
  draft: LeadStoreState,
  at: number,
  text: string,
  taskId: string | null,
): string {
  onlyUser(actor, "create a pull request");
  return recordUserText(draft, at, text, "create_pr", taskId, taskId === null ? null : "explicit");
}

/** The card text the owner OK'd for one backlog item; the item's goals and commands point at it. */
export function recordPlanOk(draft: LeadStoreState, at: number, text: string, taskId: string | null): string {
  return recordUserText(draft, at, text, "plan_ok", taskId, taskId === null ? null : "explicit");
}
