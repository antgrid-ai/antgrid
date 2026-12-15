// How the Lead reads the owner's messages, and the owner's correction of that
// reading. Nothing here lets the Lead start work: a reading is a label and, at
// most, the owner's own words forwarded verbatim to a task's running agents.

import {
  LeadRefusal,
  citesTask,
  uncite,
  type LeadMessageTriage,
  type LeadStoreState,
  type LeadTask,
  type UserMessage,
} from "../contracts";
import type { LeadCtx } from "../service";
import { releaseTaskDecisions } from "./decisions";
import { resolveLeadQuestionsFor } from "./ask-user";
import { sendThroughGate } from "./workers";
import { dropEmptyProposedLanding } from "./landings";
import {
  findTask,
  hist,
  isFinished,
  messageById,
  notPublishTask,
  requireLeadOpen,
  requireUser,
  type Actor,
  type Result,
} from "./tasks";

export type WorkerSendStatus = {
  taskId: string;
  workerId: string;
  status: "queued" | "held_for_approval" | "refused";
  code?: string;
};

const OUTCOMES = ["discussion", "follow_up", "new_goal", "new_ask", "unclear"] as const;
type Outcome = LeadMessageTriage["outcome"];

const isOwnerChat = (m: UserMessage): boolean => (m.via === "chat" || m.via === "add_to_task") && m.trimmed !== true;

/** Writes the Lead's reading onto a message. A fresh reading answers a Not this tap, so it clears it. */
export function setTriage(
  d: LeadStoreState,
  m: UserMessage,
  outcome: Outcome,
  taskIds: readonly string[],
  assumed?: string,
  at: number = Date.now(),
): void {
  void d;
  m.triage = {
    outcome,
    taskIds: [...taskIds].slice(0, 5),
    at,
    ...(assumed !== undefined ? { assumed } : {}),
    ...(m.triage?.forwardedAt !== undefined ? { forwardedAt: m.triage.forwardedAt } : {}),
  };
}

/** Joins a message to a task the Lead chose, never moving one the owner placed. */
function citeFor(m: UserMessage, task: LeadTask, taskTitle: (id: string) => string | undefined): void {
  if (m.taskId === null) {
    m.taskId = task.id;
    m.binding = "lead";
    return;
  }
  if (citesTask(m, task.id)) return;
  if (m.binding !== "lead") {
    throw new LeadRefusal(
      "MESSAGE_NOT_BOUND",
      `The user put this message on task "${taskTitle(m.taskId) ?? "another task"}". Leave it there, or ask the user.`,
    );
  }
  if ((m.alsoTaskIds ?? []).length >= 5) {
    throw new LeadRefusal("INVALID_ARGUMENT", "That message already backs as many tasks as it can.");
  }
  m.alsoTaskIds = [...(m.alsoTaskIds ?? []), task.id];
}

/** Why one of a task's running agents cannot take a line from the owner right
 *  now, in the codes the Lead's own send_to_worker would refuse with. */
function notSendable(ctx: LeadCtx, task: LeadTask, workerId: string): string | undefined {
  const state = ctx.read();
  const w = state.workers.find((x) => x.sessionId === workerId);
  if (!w || w.gone === true) return "WORKER_GONE";
  if (task.busy) return "TASK_BUSY";
  if (task.state !== "working") return "TASK_NOT_ACTIVE";
  if (task.hold || ctx.stall.sendGateClosed(task.stall)) return "TASK_HELD";
  if (w.inControl !== undefined) return "WORKER_BUSY_USER";
  if (state.needsYou.some((n) => n.resolvedAt === undefined && n.kind === "worker_failed" && n.workerId === w.sessionId)) {
    return "WORKER_FAILED";
  }
  return undefined;
}

/** Sends one line to every running agent of a task, or only to `only`. A
 *  refusal is reported per agent, never as a failure of the call, so the Lead
 *  knows what reached whom and does not resend. */
async function sendToEachWorker(
  ctx: LeadCtx,
  taskId: string,
  text: string,
  from: "lead" | "user",
  only?: readonly string[],
): Promise<WorkerSendStatus[]> {
  const ids = ctx
    .read()
    .workers.filter((w) => w.taskId === taskId && w.gone !== true && w.wantRunning && (only === undefined || only.includes(w.sessionId)))
    .map((w) => w.sessionId);
  const out: WorkerSendStatus[] = [];
  for (const workerId of ids) {
    // Re-read per agent: a send can put the task on hold for the next one.
    const task = findTask(ctx.read(), taskId);
    const code = notSendable(ctx, task, workerId);
    if (code !== undefined) {
      out.push({ taskId, workerId, status: "refused", code });
      continue;
    }
    try {
      const r = await sendThroughGate(ctx, taskId, workerId, text, { from });
      if (r.status === "refused") out.push({ taskId, workerId, status: "refused", code: r.code });
      else out.push({ taskId, workerId, status: r.status });
    } catch (err) {
      out.push({ taskId, workerId, status: "refused", code: err instanceof LeadRefusal ? err.code : "INTERNAL" });
    }
  }
  return out;
}

/** A line Antgrid or the Lead wrote, to every running agent of a task. It is
 *  never labelled as the owner's words, whatever owner quotes it carries. */
export async function sendToTaskWorkers(ctx: LeadCtx, taskId: string, text: string): Promise<WorkerSendStatus[]> {
  return sendToEachWorker(ctx, taskId, text, "lead");
}

/** A line Antgrid wrote, to one agent of a task, through the same outbound floor. */
export async function sendToTaskWorker(ctx: LeadCtx, taskId: string, workerId: string, text: string): Promise<WorkerSendStatus> {
  const [out] = await sendToEachWorker(ctx, taskId, text, "lead", [workerId]);
  return out ?? { taskId, workerId, status: "refused", code: "WORKER_GONE" };
}

/** The only line an agent is told comes from the owner: the stored text of a
 *  message the owner typed in the chat, read here rather than taken from the
 *  caller, so nothing the Lead writes can travel under the owner's name. */
async function forwardOwnerWords(ctx: LeadCtx, taskId: string, userMessageId: string): Promise<WorkerSendStatus[]> {
  const m = messageById(ctx.read(), userMessageId);
  if (!isOwnerChat(m)) throw new LeadRefusal("INVALID_ARGUMENT", "Only a message the user typed in the chat can be forwarded.");
  return sendToEachWorker(ctx, taskId, m.text, "user");
}

export async function triageMessage(
  ctx: LeadCtx,
  actor: Actor,
  i: { userMessageId: string; outcome: Outcome; taskIds?: string[]; forward?: true; assumed?: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead reads messages.");
  if (!OUTCOMES.includes(i.outcome)) throw new LeadRefusal("INVALID_ARGUMENT", "Unknown outcome.");
  const needsTask = i.outcome === "follow_up" || i.outcome === "new_goal";
  if (needsTask && (i.taskIds ?? []).length === 0) throw new LeadRefusal("INVALID_ARGUMENT", `${i.outcome} needs taskIds.`);
  if (i.forward && i.outcome !== "follow_up") {
    throw new LeadRefusal("INVALID_ARGUMENT", "Only a follow-up can be forwarded to agents.");
  }
  const taskIds = [...new Set(i.taskIds ?? [])].slice(0, 5);
  await ctx.mutate((d) => {
    requireLeadOpen(d);
    const m = messageById(d, i.userMessageId);
    if (!isOwnerChat(m)) throw new LeadRefusal("INVALID_ARGUMENT", "Only a message the user typed in the chat can be read this way.");
    const tasks = taskIds.map((id) => findTask(d, id));
    for (const t of tasks) notPublishTask(t);
    if (needsTask) {
      for (const t of tasks) {
        if (isFinished(t)) throw new LeadRefusal("TASK_FINISHED", "That task is finished.");
      }
      for (const t of tasks) citeFor(m, t, (id) => d.tasks.find((x) => x.id === id)?.title);
    }
    // A discussion or new ask may name tasks for display; only a follow-up or new goal binds.
    setTriage(d, m, i.outcome, taskIds, i.assumed, ctx.now());
    for (const t of tasks) ctx.idleTold.delete(t.id);
  });
  if (!i.forward) return { triage: i.outcome, forwarded: [] };

  const forwarded: WorkerSendStatus[] = [];
  for (const taskId of taskIds) forwarded.push(...(await forwardOwnerWords(ctx, taskId, i.userMessageId)));
  await ctx.mutate((d) => {
    const m = messageById(d, i.userMessageId);
    if (m.triage && forwarded.some((f) => f.status === "queued")) m.triage.forwardedAt = ctx.now();
    for (const taskId of taskIds) {
      const t = d.tasks.find((x) => x.id === taskId);
      if (!t) continue;
      const n = forwarded.filter((f) => f.taskId === taskId && f.status === "queued").length;
      hist(t, ctx.now(), "words_forwarded", n > 0 ? "The user's words went to the agent." : "The user's words did not reach an agent.");
    }
  });
  return { triage: i.outcome, forwarded };
}

const isUnreadChat = (m: UserMessage): boolean =>
  m.via === "chat" && m.trimmed !== true && m.triage === undefined && m.taskId === null && (m.binding ?? null) === null;

/** Files a chat message the Lead's finished turn read and left unfiled as a discussion, which is how the app already draws it. The Lead's own filing tools set a reading first, so this only fills the gap and never overwrites one. */
export async function fileUnreadAsDiscussion(ctx: LeadCtx, messageId: string): Promise<void> {
  const unread = (d: LeadStoreState): UserMessage | undefined => {
    const m = d.userMessages.find((x) => x.id === messageId);
    return m && isUnreadChat(m) ? m : undefined;
  };
  // Checked before the lock too, so the common case of an already-filed message writes nothing.
  if (!unread(ctx.read())) return;
  await ctx.mutate((d) => {
    const m = unread(d);
    if (m) setTriage(d, m, "discussion", [], undefined, ctx.now());
  });
}

/** The owner's correction of a reading. The Lead is told and reads the message again. */
export async function notThis(ctx: LeadCtx, actor: Actor, a: { userMessageId: string }): Promise<Result> {
  requireUser(actor, "correct a reading");
  const out = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const m = messageById(d, a.userMessageId);
    if (!isOwnerChat(m)) throw new LeadRefusal("INVALID_ARGUMENT", "Only a chat message can be corrected this way.");
    const at = ctx.now();
    const reading = m.triage?.outcome ?? "discussion";
    const passed = m.triage?.forwardedAt !== undefined ? 1 : 0;
    m.triage = { outcome: m.triage?.outcome ?? "unclear", taskIds: m.triage?.taskIds ?? [], at: m.triage?.at ?? at, ...(m.triage?.forwardedAt !== undefined ? { forwardedAt: m.triage.forwardedAt } : {}), notThisAt: at };
    let title = "";
    const startedFirst = d.tasks.some((t) => t.firstMessageId === m.id && t.state !== "draft");
    if (m.binding === "lead" && !startedFirst) {
      const cited = d.tasks.filter((t) => citesTask(m, t.id));
      title = cited[0]?.title ?? "";
      for (const t of cited) {
        uncite(m, t.id);
        ctx.idleTold.delete(t.id);
        if (t.state === "draft" && !d.userMessages.some((x) => citesTask(x, t.id))) {
          releaseTaskDecisions(d, t.id);
          resolveLeadQuestionsFor(d, at, t.id);
          d.tasks = d.tasks.filter((x) => x.id !== t.id);
          dropEmptyProposedLanding(d, t.base?.landingId);
        } else if (!isFinished(t)) {
          hist(t, at, "triage_undone", "The user said a message did not belong to this task.");
        }
      }
    }
    return { id: m.id, reading, t: title, passed };
  });
  ctx.event("user_not_this", { id: out.id, reading: out.reading, t: out.t, passed: out.passed }, []);
  return {};
}

export async function makeTaskFrom(ctx: LeadCtx, actor: Actor, a: { userMessageId: string }): Promise<Result> {
  requireUser(actor, "turn a message into a task");
  const id = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const m = messageById(d, a.userMessageId);
    if (m.via !== "chat" || m.trimmed === true) {
      throw new LeadRefusal("INVALID_ARGUMENT", "Only a chat message can be turned into a task.");
    }
    return m.id;
  });
  ctx.event("user_make_task", { id }, []);
  return {};
}
