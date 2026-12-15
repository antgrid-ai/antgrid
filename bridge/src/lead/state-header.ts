// The record Antgrid appends to what it tells the Lead, built from the store at
// the moment of delivery so a queued line never carries a stale picture. Pure
// and synchronous: no git, no awaits, no writes, and no imports from
// commands/* (they reach the service, which reaches this file).

import { z } from "zod";
import { logger } from "../logger";
import { backlogItemView, backlogSummary, firstUnfinishedDep } from "./backlog-order";
import { LEAD_LINE_TASK_IDS_MAX, STATE_TASKS_MAX, isUnmergedDone, taskBaseBranch, type LeadStoreState, type LeadTask, type LeadWorkerMode } from "./contracts";
import { liveDecisionsFor, projectDecisions } from "./decisions";
import type { LeadQueuedLine } from "./outbox";
import {
  renderLeadStateBlock,
  type LeadStateGoalView,
  type LeadStateTaskView,
  type LeadStateView,
} from "./templates";
import { clockLabel } from "./turn-outcome";

const log = logger.child({ component: "lead" });

/** The project part keeps this many decisions; the rest are counted. */
const PROJECT_DECISIONS_SHOWN = 8;

const GOAL_ORDER = { active: 0, open: 1, done: 2 } as const;
const HOLD_WORD = { stuck: "stuck", runaway: "held as a loop", lead_stopped: "Lead stopped" } as const;

function goalViews(task: LeadTask): { goals: LeadStateGoalView[]; dropped: number } {
  const live = task.goals.filter((g) => g.state !== "dropped");
  const ordered = [...live].sort(
    (a, b) => GOAL_ORDER[a.state as keyof typeof GOAL_ORDER] - GOAL_ORDER[b.state as keyof typeof GOAL_ORDER],
  );
  return {
    goals: ordered.map((g) => ({
      title: g.title,
      stateWord:
        g.state === "done" ? (g.waived ? "done without proof" : "done") : g.state === "active" ? "in progress" : "to do",
      ...(g.assumed !== undefined ? { assumed: true } : {}),
    })),
    dropped: task.goals.length - live.length,
  };
}

function taskView(state: LeadStoreState, task: LeadTask, now: number): LeadStateTaskView {
  const { goals, dropped } = goalViews(task);
  const dep = firstUnfinishedDep(state, task);
  const landsOn = taskBaseBranch(task);
  const backlog = backlogItemView(state, task.id);
  const answers = new Set(state.userMessages.filter((m) => m.via === "answer").map((m) => m.id));
  return {
    id: task.id,
    title: task.title,
    stateWord: task.state,
    closed: task.closedAt !== undefined,
    ...(isUnmergedDone(task, state.landings) ? { notMerged: true as const } : {}),
    ...(task.hold ? { hold: HOLD_WORD[task.hold.kind] } : {}),
    userInControl: state.workers.some((w) => w.taskId === task.id && !w.gone && w.inControl !== undefined),
    ...(landsOn !== undefined ? { landsOn } : {}),
    ...(dep ? { waitsFor: dep.title } : {}),
    waitsForUser: state.needsYou.some(
      (r) => r.taskId === task.id && r.resolvedAt === undefined && r.waitsOn !== "lead",
    ),
    goals,
    droppedGoals: dropped,
    ...(task.now
      ? {
          now: {
            text: task.now.text,
            who: task.now.by === "worker" ? ("the agent" as const) : ("Antgrid" as const),
            when: clockLabel(task.now.at, now),
          },
        }
      : {}),
    decisions: liveDecisionsFor(state, task.id)
      .filter((d) => d.scope === "task")
      .map((d) => ({
        text: d.text,
        source: answers.has(d.sourceMessageId) ? ("user's answer to the agent" as const) : ("user" as const),
        when: clockLabel(d.at, now),
      })),
    ...(backlog ? { backlog } : {}),
  };
}

/** Null when none of the ids is a task. */
export function leadStateView(
  state: LeadStoreState,
  taskIds: readonly string[],
  now: number,
): (LeadStateView & { workerMode?: LeadWorkerMode }) | null {
  const tasks: LeadTask[] = [];
  const seen = new Set<string>();
  for (const id of taskIds) {
    if (seen.has(id)) continue;
    seen.add(id);
    const task = state.tasks.find((t) => t.id === id);
    if (task) tasks.push(task);
  }
  if (tasks.length === 0) return null;

  const project = projectDecisions(state);
  const summary = backlogSummary(state);
  const showBacklog = summary.upNext + summary.suggestions > 0 || summary.keepGoing;
  return {
    asOf: clockLabel(now, now),
    ...(state.lead ? { workerMode: state.lead.workerMode } : {}),
    projectDecisions: project
      .slice(0, PROJECT_DECISIONS_SHOWN)
      .map((d) => ({ text: d.text, when: clockLabel(d.at, now) })),
    projectDecisionsMore: Math.max(0, project.length - PROJECT_DECISIONS_SHOWN),
    ...(showBacklog ? { projectBacklog: summary } : {}),
    tasks: tasks.slice(0, STATE_TASKS_MAX).map((t) => taskView(state, t, now)),
    omitted: Math.max(0, tasks.length - STATE_TASKS_MAX),
  };
}

const TaskIdsSchema = z.array(z.string().min(1).max(64)).max(LEAD_LINE_TASK_IDS_MAX);

/** A malformed field reads as absent: the line is still delivered, without a block. */
function taskIdsOf(line: LeadQueuedLine): readonly string[] {
  const parsed = TaskIdsSchema.safeParse((line as { taskIds?: unknown }).taskIds);
  return parsed.success ? parsed.data : [];
}

const BLOCK_KINDS = new Set(["lead-report", "lead-event"]);

/** Only what the bridge tells the Lead carries a block: the user's own words and
 *  a worker's instruction are returned untouched, as the same object. */
export function withStateBlock(line: LeadQueuedLine, state: LeadStoreState, now: number): LeadQueuedLine {
  if (!BLOCK_KINDS.has(line.kind)) return line;
  const ids = taskIdsOf(line);
  if (ids.length === 0) return line;
  const view = leadStateView(state, ids, now);
  if (!view) return line;
  const block = renderLeadStateBlock(view);
  log.debug({ kind: line.kind, tasks: view.tasks.length, omitted: view.omitted, chars: block.length }, "lead_state_block");
  return { ...line, text: `${line.text}\n\n${block}` };
}

/** The tasks a restart interrupted, in the order the owner made them. */
export function restartedTaskIds(state: LeadStoreState): string[] {
  return state.tasks
    .filter((t) => (t.state === "working" || t.state === "paused") && t.closedAt === undefined)
    .sort((a, b) => a.order - b.order)
    .map((t) => t.id);
}
