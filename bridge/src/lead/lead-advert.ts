import {
  TITLE_MAX,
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
      const q = item.approvalId ? state.approvals.find((a) => a.id === item.approvalId)?.question?.trim() : undefined;
      text = q ? q : "An agent wants to run a command.";
      break;
    }
    case "stuck":
      text = "Stuck a second time";
      break;
    case "runaway":
      text = "The lead was paused";
      break;
    case "worker_exited": {
      const goal = item.goalId ? task?.goals.find((g) => g.id === item.goalId)?.title : undefined;
      text = `${goal ?? task?.title ?? "An agent"} stopped unexpectedly`;
      break;
    }
    case "no_proof":
      text = "Marked done without proof";
      break;
    case "lead_stopped":
      text = "The lead stopped";
      break;
    case "base_blocked":
      text = `Can't merge ${taskName} yet`;
      break;
    case "final_check_blocked":
      text = `Couldn't run the final check for ${taskName}`;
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
      const asked = item.ask?.questions[0]?.text.replace(/\s+/g, " ").trim() || "The lead has a question.";
      const more = (item.ask?.questions.length ?? 1) - 1;
      const suffix = more > 0 ? ` (+${more} more)` : "";
      text = `${asked.slice(0, QUESTION_MAX - suffix.length)}${suffix}`;
      break;
    }
    case "lead_unavailable": {
      const reason = item.detail?.reason;
      text = reason === "sign_in" ? "The lead can't sign in" : reason === "error" ? "The lead keeps failing" : "Lead unavailable";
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

/** The sidebar's view of the Lead, built only from a running core's state: a
 *  project that is not warm sends none, so there is no cold-read path. */
export function leadAdvertSummary(state: LeadStoreState): LeadAdvertSummary | undefined {
  const lead = state.lead;
  const byId = new Map(state.tasks.map((t) => [t.id, t]));
  // Stored state is enough: the wire derivation only refines "working", and
  // none of the counts below tell those refinements apart.
  const counted = state.tasks.filter((t) => t.closedAt === undefined && t.state !== "draft");
  const alive = (taskId: string | null) => taskId === null || byId.get(taskId)?.closedAt === undefined;

  const items: { taskId: string | null; title: string; question: string; since: number }[] = [];
  const mirrored = new Set<string>();
  for (const n of state.needsYou) {
    // A held question is the Lead's to read first; it counts only once it is the user's.
    if (n.resolvedAt !== undefined || n.waitsOn === "lead" || !alive(n.taskId)) continue;
    if (n.approvalId) mirrored.add(n.approvalId);
    items.push({
      taskId: n.taskId,
      title: n.taskId ? (byId.get(n.taskId)?.title ?? "") : "",
      question: needsYouQuestion(n, state),
      since: n.since,
    });
  }
  for (const a of state.approvals) {
    if (a.state !== "open" || mirrored.has(a.id) || !alive(a.taskId)) continue;
    items.push({
      taskId: a.taskId,
      title: byId.get(a.taskId)?.title ?? "",
      question: needsYouQuestion({ kind: "approval", taskId: a.taskId, approvalId: a.id }, state),
      since: a.createdAt,
    });
  }
  if (!lead && counted.length === 0 && items.length === 0) return undefined;
  items.sort((a, b) => b.since - a.since);

  return {
    open: lead !== null && lead.status !== "closed",
    status: lead?.status ?? "closed",
    ...(lead ? { sessionId: lead.sessionId } : {}),
    tasks: counted.length,
    drafts: state.tasks.filter((t) => t.closedAt === undefined && t.state === "draft").length,
    unfinished: counted.filter((t) => t.state !== "done" && t.state !== "cancelled").length,
    needsYou: items.length,
    needsYouItems: items.slice(0, ITEMS_MAX).map((i) => ({ ...i, title: i.title.slice(0, TITLE_MAX) })),
  };
}
