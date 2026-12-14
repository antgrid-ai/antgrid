import {
  LEAD_STATE_MAX_BYTES,
  LeadRefusal,
  isReportOnly,
  SHORT_TITLE_MAX,
  TASK_WIRE_TARGET_BYTES,
  USER_MESSAGE_PREVIEW_MAX,
  type LeadApproval,
  type LeadApprovalWire,
  type LeadDraftWire,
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

const WIRE_APPROVALS_MAX = 50;
const WIRE_NEEDS_YOU_MAX = 50;
const WIRE_WORKERS_MAX = 32;
const WIRE_USER_MESSAGES_MAX = 100;
const WIRE_COMMAND_MAX = 500;
const FIRST_WORDS = 8;
const FULL_QUESTIONS = 3;
const OLD_QUESTION_PROMPT_MAX = 200;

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

function wireState(task: LeadTask, needsYouIds: readonly string[], workers: readonly LeadWorker[]): LeadTaskWire["state"] {
  if (task.state === "draft") throw new LeadRefusal("INTERNAL", "A draft has no wire state.");
  if (task.state !== "working") return task.state;
  if (needsYouIds.length > 0) return "needs_you";
  if (workers.some((w) => w.taskId === task.id && w.inControl)) return "in_control";
  return "working";
}

function startedTaskWire(
  task: LeadTask,
  state: LeadStoreState,
  needsYouIds: string[],
): LeadTaskWire {
  const live = task.goals.filter((g) => g.state !== "dropped");
  const first = state.userMessages.find((m) => m.id === task.firstMessageId);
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
    n: live.filter((g) => g.state === "done").length,
    m: live.length,
    // A done goal is fresh by construction: freshness loss sets the goal back to open.
    goals: task.goals.map((g) => ({
      id: g.id, title: g.title, ref: g.ref, state: g.state, proofKind: g.proof.kind, fresh: g.state === "done",
    })),
    ...(task.now ? { now: task.now } : {}),
    ...(task.hold ? { hold: task.hold } : {}),
    busy: task.busy !== undefined,
    ...(task.lastActivityAt !== undefined ? { lastActivityAt: task.lastActivityAt } : {}),
    ...(task.doneSummary !== undefined ? { doneSummary: task.doneSummary } : {}),
    ...(task.doneWithoutProof !== undefined ? { doneWithoutProof: task.doneWithoutProof } : {}),
    ...(task.integration
      ? {
          integration: {
            state: task.integration.state,
            ...(task.integration.mergedSha ? { mergedSha: task.integration.mergedSha } : {}),
            ...(task.integration.base ? { base: task.integration.base } : {}),
          },
        }
      : {}),
    ...(task.dependsOnTaskId ? { dependsOnTaskId: task.dependsOnTaskId } : {}),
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
  let goals = task.goals.filter((g) => g.state === "open" || g.state === "active");
  const withGoals = (): LeadTaskWire => ({ ...task, goals });
  if (byteSize(withGoals()) > TASK_WIRE_TARGET_BYTES) {
    goals = goals.map((g) => (g.title.length > SHORT_TITLE_MAX ? { ...g, title: `${g.title.slice(0, SHORT_TITLE_MAX - 1)}…` } : g));
  }
  while (goals.length > 0 && byteSize(withGoals()) > TASK_WIRE_TARGET_BYTES) goals = goals.slice(0, -1);
  return withGoals();
}

/** Last resort when many tasks together still overflow: goal rows go before any task does. */
function fitFrame(frame: LeadStateWire): LeadStateWire {
  let size = byteSize(frame);
  if (size <= LEAD_STATE_MAX_BYTES) return frame;
  const tasks = [...frame.tasks];
  const order = tasks
    .map((t, i) => ({ i, bytes: t.state === "draft" ? 0 : byteSize(t.goals) }))
    .sort((a, b) => b.bytes - a.bytes);
  for (const { i, bytes } of order) {
    if (size <= LEAD_STATE_MAX_BYTES || bytes === 0) break;
    const t = tasks[i]!;
    if (t.state === "draft") continue;
    tasks[i] = { ...t, goals: [] };
    size -= bytes - 2;
  }
  let needsYou = frame.needsYou;
  if (size > LEAD_STATE_MAX_BYTES) {
    // Last resort after goals: option lists go oldest first, and the rows themselves stay.
    needsYou = [...needsYou];
    const oldestFirst = needsYou
      .map((n, i) => ({ n, i }))
      .filter(({ n }) => n.question?.options && n.question.options.length > 0)
      .sort((a, b) => a.n.since - b.n.since);
    for (const { n, i } of oldestFirst) {
      if (size <= LEAD_STATE_MAX_BYTES) break;
      const q = n.question!;
      const before = byteSize(n);
      const { options: _o, ...rest } = q;
      const next = { ...n, question: { ...rest, more: (q.more ?? 0) + (q.options?.length ?? 0) } };
      needsYou[i] = next;
      size -= before - byteSize(next);
    }
  }
  return { ...frame, tasks, needsYou };
}

function draftWire(task: LeadTask, state: LeadStoreState, needsYouIds: string[]): LeadDraftWire {
  const { history: _h, historyDropped: _d, stall: _s, integration: _i, ...rest } = task;
  const first = state.userMessages.find((m) => m.id === task.firstMessageId);
  return { ...rest, state: "draft", firstWords: firstWords(first?.text ?? ""), needsYouIds };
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
 * the newest open questions keep their options; older ones shrink to a prompt
 * and a count of what was cut.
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
    const more = (n.question.more ?? 0) + (options?.length ?? 0);
    return {
      ...n,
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
    goalIds: w.goalIds,
    tool: w.tool,
    branch: w.branch,
    checkoutKind: w.checkoutKind,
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
  return { id: m.id, at: m.at, taskId: m.taskId, binding: m.binding, via: m.via, preview: preview(m.text) };
}

export function buildLeadStateWire(input: {
  state: LeadStoreState;
  projectId: string;
  now: number;
  storeUnreadable: boolean;
  storeWriteFailing: boolean;
  quiet: boolean;
  running: (sessionId: string) => boolean;
}): LeadStateWire {
  const { state, projectId, now, quiet } = input;
  if (input.storeUnreadable) {
    return {
      projectId, at: now, storeUnreadable: true, lead: null,
      tasks: [], approvals: [], needsYou: [], workers: [], userMessages: [], quiet,
    };
  }

  const unresolved = openNeedsYou(state);
  const idsByTask = new Map<string, string[]>();
  for (const n of unresolved) {
    if (n.taskId === null) continue;
    const ids = idsByTask.get(n.taskId) ?? [];
    ids.push(n.id);
    idsByTask.set(n.taskId, ids);
  }

  const visible = state.tasks.filter((t) => !isClosed(t)).sort((a, b) => a.order - b.order);
  const visibleIds = new Set(visible.map((t) => t.id));
  const tasks = visible.map((t) => {
    const ids = idsByTask.get(t.id) ?? [];
    return t.state === "draft" ? draftWire(t, state, ids) : fitTaskWire(startedTaskWire(t, state, ids));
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

  return fitFrame({
    projectId,
    at: now,
    ...(input.storeWriteFailing ? { storeWriteFailing: true } : {}),
    lead: lead
      ? {
          sessionId: lead.sessionId, tool: lead.tool, status: lead.status, concurrency: lead.concurrency,
          ...(since !== undefined ? { since } : {}),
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
    userMessages: state.userMessages.slice(-WIRE_USER_MESSAGES_MAX).map(userMessageWire),
    quiet,
  });
}

/** `get_task`: everything the light frame leaves out, minus the bridge-only ring and evidence output. */
export function buildLeadTaskDetail(state: LeadStoreState, taskId: string): LeadTaskDetail {
  const task = state.tasks.find((t) => t.id === taskId);
  if (!task) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${taskId}. Call get_state to see the current ids.`);
  const { history: _h, historyDropped: _d, stall: _s, ...rest } = task;
  return {
    ...rest,
    evidence: state.evidence.filter((e) => e.taskId === taskId).map(({ outputTail: _o, ...e }) => e),
  };
}
