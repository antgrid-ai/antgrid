import { sanitizeProvenanceLabel } from "../session-bus/delivery";
import {
  TITLE_MAX,
  isAnswered,
  type LeadAdvertSummary,
  type LeadNeedsYou,
  type LeadNeedsYouKind,
  type LeadStoreState,
} from "./contracts";

const ITEMS_MAX = 5;
const QUESTION_MAX = 120;

/** The advert of a project whose lead.json could not be read: it dots the
 *  project so the user opens it and sees the Reset card. One wait with no item,
 *  so the row is dotted without claiming a question the bridge cannot read. */
export const UNREADABLE_LEAD_ADVERT: LeadAdvertSummary = Object.freeze({
  open: false,
  status: "stopped",
  tasks: 0,
  drafts: 0,
  unfinished: 0,
  needsYou: 1,
  needsYouItems: [],
  storeUnreadable: true,
});

/** The words of one wait, shared by the advert and the push planner so a
 *  sidebar row and the notification for the same event never disagree. */
export function needsYouQuestion(
  item: {
    kind: LeadNeedsYouKind;
    taskId: string | null;
    goalId?: string;
    approvalId?: string;
    question?: { prompt: string };
    plain?: { prompt: string };
    ask?: LeadNeedsYou["ask"];
    detail?: LeadNeedsYou["detail"];
  },
  state: LeadStoreState,
): string {
  const task = item.taskId ? state.tasks.find((t) => t.id === item.taskId) : undefined;
  const taskName = task?.title ?? "this task";
  let text: string;
  switch (item.kind) {
    case "approval": {
      const a = item.approvalId ? state.approvals.find((x) => x.id === item.approvalId) : undefined;
      text = a?.kind === "lead_prompt" ? "The orchestrator wants to run a command." : "An agent wants to run a command.";
      break;
    }
    case "worker_exited": {
      const goal = item.goalId ? task?.goals.find((g) => g.id === item.goalId)?.title : undefined;
      text = `${goal ?? task?.title ?? "An agent"} stopped unexpectedly`;
      break;
    }
    case "no_proof":
      text = "No proof for this goal";
      break;
    case "lead_stopped":
      text = "The orchestrator stopped";
      break;
    case "cleanup_held":
      text = `Couldn't clean up ${taskName}`;
      break;
    case "cancel_confirm":
      text = `Cancel ${taskName}?`;
      break;
    case "worker_question":
      text = (item.plain?.prompt ?? item.question?.prompt)?.replace(/\s+/g, " ").trim() || "An agent has a question.";
      break;
    case "lead_question": {
      const asked = item.ask?.questions[0]?.text.replace(/\s+/g, " ").trim() || "The orchestrator has a question.";
      const more = (item.ask?.questions.length ?? 1) - 1;
      const suffix = more > 0 ? ` (+${more} more)` : "";
      text = `${asked.slice(0, QUESTION_MAX - suffix.length)}${suffix}`;
      break;
    }
    case "lead_unavailable": {
      const reason = item.detail?.reason;
      text = reason === "sign_in" ? "The orchestrator can't sign in" : reason === "error" ? "The orchestrator keeps failing" : "Orchestrator unavailable";
      break;
    }
    case "worker_failed": {
      const named = item.detail?.agent;
      const agent = typeof named === "string" && named ? named : "An agent";
      text = item.detail?.reason === "sign_in" ? `${agent} can't sign in` : `${agent} keeps failing`;
      break;
    }
    default: {
      const never: never = item.kind;
      return never;
    }
  }
  return text.slice(0, QUESTION_MAX);
}

export interface OpenUserWait {
  taskId: string | null;
  title: string;
  question: string;
  /** What the card holds up, in words the bridge wrote. An agent's own words never reach the Lead outside a fence, so the question text is not used here. */
  label: string;
  since: number;
}

const WAIT_LABEL: Record<LeadNeedsYouKind, string> = {
  approval: "an approval for a command",
  worker_exited: "an agent that stopped unexpectedly",
  no_proof: "a goal with no proof",
  lead_stopped: "the orchestrator being stopped",
  cleanup_held: "a cleanup that was held",
  cancel_confirm: "a cancel waiting to be confirmed",
  worker_question: "a question from an agent",
  lead_question: "your question to the user",
  lead_unavailable: "the orchestrator being unavailable",
  worker_failed: "an agent that keeps failing (nothing is held)",
};

/** Every card the user has not answered, newest first: the Lead's questions,
 *  agents' questions and approvals, and the rows that need the user's decision.
 *  A held question is the Lead's to read first; it counts only once it is the user's. */
export function openUserWaits(state: LeadStoreState): OpenUserWait[] {
  const byId = new Map(state.tasks.map((t) => [t.id, t]));
  const alive = (taskId: string | null) => taskId === null || byId.get(taskId)?.closedAt === undefined;
  const items: OpenUserWait[] = [];
  const mirrored = new Set<string>();
  for (const n of state.needsYou) {
    if (n.resolvedAt !== undefined || n.waitsOn === "lead" || !alive(n.taskId)) continue;
    if (n.approvalId) mirrored.add(n.approvalId);
    items.push({
      taskId: n.taskId,
      title: n.taskId ? (byId.get(n.taskId)?.title ?? "") : "",
      question: needsYouQuestion(n, state),
      label: n.kind === "worker_failed" && n.detail?.reason === "sign_in" ? "an agent that can't sign in" : WAIT_LABEL[n.kind],
      since: n.since,
    });
  }
  for (const a of state.approvals) {
    if (a.state !== "open" || mirrored.has(a.id) || !alive(a.taskId)) continue;
    items.push({
      taskId: a.taskId,
      title: a.taskId ? (byId.get(a.taskId)?.title ?? "") : "",
      question: needsYouQuestion({ kind: "approval", taskId: a.taskId, approvalId: a.id }, state),
      label: WAIT_LABEL.approval,
      since: a.createdAt,
    });
  }
  return items.sort((a, b) => b.since - a.since);
}

const WAITING_TASKS_SHOWN = 5;

/** A fact for the Lead's event lines: which tasks wait on an answer from the
 *  user and what each question is. Empty when nothing waits. */
export function waitingOnUserText(state: LeadStoreState): string {
  const byTask = new Map<string, string[]>();
  for (const w of openUserWaits(state)) {
    const key = w.taskId ?? "";
    const list = byTask.get(key) ?? [];
    list.push(w.label);
    byTask.set(key, list);
  }
  const parts = [...byTask.entries()].map(([id, qs]) => {
    const title = id === "" ? "the chat" : `task "${sanitizeProvenanceLabel(state.tasks.find((t) => t.id === id)?.title) ?? "untitled"}"`;
    return `${title}: ${qs.join("; ")}`;
  });
  const shown = parts.slice(0, WAITING_TASKS_SHOWN).join(" | ");
  return parts.length > WAITING_TASKS_SHOWN ? `${shown} | +${parts.length - WAITING_TASKS_SHOWN} more` : shown;
}

/** Event arguments naming what waits on the user; empty when nothing does. */
export function waitingArg(state: LeadStoreState): { waiting?: string } {
  const waiting = waitingOnUserText(state);
  return waiting ? { waiting } : {};
}

/** The sidebar's view of the Lead, built only from a running core's state: a
 *  project that is not warm sends none, so there is no cold-read path. */
export function leadAdvertSummary(state: LeadStoreState): LeadAdvertSummary | undefined {
  const lead = state.lead;
  // Stored state is enough: the wire derivation only refines "working", and
  // none of the counts below tell those refinements apart.
  const counted = state.tasks.filter((t) => t.closedAt === undefined && t.state !== "draft");
  const items = openUserWaits(state);
  if (!lead && counted.length === 0 && items.length === 0) return undefined;

  // A cancelled task has nothing to review and an answered one only something to read, so both are left out and `tasks - unfinished` is what waits for review.
  const listed = counted.filter((t) => t.state !== "cancelled" && !isAnswered(t));
  const answered = counted.filter((t) => isAnswered(t)).length;

  return {
    open: lead !== null && lead.status !== "closed",
    status: lead?.status ?? "closed",
    ...(lead ? { sessionId: lead.sessionId, tool: lead.tool } : {}),
    tasks: listed.length,
    drafts: state.tasks.filter((t) => t.closedAt === undefined && t.state === "draft").length,
    ...(answered > 0 ? { answered } : {}),
    unfinished: listed.filter((t) => t.state !== "done").length,
    needsYou: items.length,
    needsYouItems: items
      .slice(0, ITEMS_MAX)
      .map((i) => ({ taskId: i.taskId, title: i.title.slice(0, TITLE_MAX), question: i.question, since: i.since })),
  };
}
