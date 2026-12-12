import { TITLE_MAX, type LeadAdvertSummary, type LeadStoreState } from "./contracts";

const ITEMS_MAX = 5;
const QUESTION_MAX = 120;

const CARD_TITLES: Record<string, string> = {
  approval: "Needs your answer",
  stuck: "Stuck",
  runaway: "Held for looping",
  worker_exited: "An agent stopped",
  no_proof: "Done without proof",
  lead_stopped: "The lead stopped",
  base_blocked: "Merge is blocked",
  cancel_confirm: "Confirm cancel",
  cleanup_held: "Cleanup is held",
  final_check_blocked: "Final check is blocked",
};

/** The sidebar's view of the Lead, built only from a running core's state: a
 *  project that is not warm sends none, so there is no cold-read path. */
export function leadAdvertSummary(state: LeadStoreState): LeadAdvertSummary | undefined {
  const lead = state.lead;
  if (!lead) return undefined;
  const open = lead.status !== "closed";
  const tasks = state.tasks.filter((t) => t.closedAt === undefined && t.state !== "draft");
  const byId = new Map(state.tasks.map((t) => [t.id, t]));
  const alive = (taskId: string | null) => taskId === null || byId.get(taskId)?.closedAt === undefined;

  const items: { taskId: string | null; title: string; question: string; since: number }[] = [];
  const mirrored = new Set<string>();
  for (const n of state.needsYou) {
    if (n.resolvedAt !== undefined || !alive(n.taskId)) continue;
    const approval = n.approvalId ? state.approvals.find((a) => a.id === n.approvalId) : undefined;
    if (n.approvalId) mirrored.add(n.approvalId);
    items.push({
      taskId: n.taskId,
      title: n.taskId ? (byId.get(n.taskId)?.title ?? "") : "",
      question: (approval?.question ?? approval?.command ?? CARD_TITLES[n.kind] ?? "Needs you").slice(0, QUESTION_MAX),
      since: n.since,
    });
  }
  for (const a of state.approvals) {
    if (a.state !== "open" || mirrored.has(a.id) || !alive(a.taskId)) continue;
    items.push({
      taskId: a.taskId,
      title: byId.get(a.taskId)?.title ?? "",
      question: (a.question ?? a.command).slice(0, QUESTION_MAX),
      since: a.createdAt,
    });
  }
  items.sort((a, b) => b.since - a.since);

  return {
    open,
    status: lead.status,
    ...(open ? { sessionId: lead.sessionId } : {}),
    tasks: tasks.length,
    unfinished: tasks.filter((t) => t.state !== "done" && t.state !== "cancelled").length,
    needsYou: items.length,
    needsYouItems: items.slice(0, ITEMS_MAX).map((i) => ({ ...i, title: i.title.slice(0, TITLE_MAX) })),
  };
}
