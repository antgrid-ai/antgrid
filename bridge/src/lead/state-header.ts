// The record Antgrid appends to what it tells the Lead, built from the store at
// the moment of delivery so a queued line never carries a stale picture. Pure
// and synchronous: no git, no awaits, no writes, and no imports from
// commands/* (they reach the service, which reaches this file).

import { z } from "zod";
import { NO_CUSTOM_INSTRUCTIONS, type CustomInstructionsRead } from "../custom-instructions";
import { logger } from "../logger";
import { MAX_DELIVERY_CHARS } from "../session-bus/delivery";
import { todoItemView, todosSummary, firstUnfinishedDep } from "./todo-order";
import { isAnswered, LEAD_LINE_TASK_IDS_MAX, STATE_BLOCK_MAX, STATE_TASKS_MAX, taskBaseBranch, type LeadStoreState, type LeadTask, type LeadWorkerMode } from "./contracts";
import { stopAt, unpassedStop, workFollows } from "./stops";
import { deadDep, lastReportAt, slotUsage, type SlotUsage } from "./slots";
import { leadReportingDecisions, liveDecisionsFor, projectDecisions } from "./decisions";
import { openUserWaits } from "./lead-advert";
import type { LeadQueuedLine } from "./outbox";
import {
  CUSTOM_INSTRUCTIONS_CLEARED,
  renderCustomInstructions,
  renderLeadStateBlock,
  type LeadStateGoalView,
  type LeadStateTaskView,
  type LeadStateView,
} from "./templates";
import { clockLabel } from "./turn-outcome";

const log = logger.child({ component: "lead" });

/** The limit is at most 5 but a resume can briefly exceed it; the slots line never lists more. */
const SLOT_HOLDERS_SHOWN = 8;

/** The project part keeps this many decisions; the rest are counted. */
const PROJECT_DECISIONS_SHOWN = 8;

const GOAL_ORDER = { active: 0, open: 1, done: 2 } as const;
const HOLD_WORD = { lead_stopped: "orchestrator stopped" } as const;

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
      ...(g.state !== "done" ? { id: g.id, expects: g.expects } : {}),
      ...(unpassedStop(g) && (g.state !== "done" || workFollows(task.goals, g)) ? { stop: g.stop!.kind } : {}),
    })),
    dropped: task.goals.length - live.length,
  };
}

function taskView(state: LeadStoreState, task: LeadTask, now: number, slots: SlotUsage): LeadStateTaskView {
  const { goals, dropped } = goalViews(task);
  const dead = deadDep(state, task.afterTaskIds);
  const dep = dead ? undefined : firstUnfinishedDep(state, task);
  const waitId = task.state === "paused" ? task.waitingOnTaskId : undefined;
  const declared = waitId !== undefined ? state.tasks.find((t) => t.id === waitId) : undefined;
  const declaredDead = waitId !== undefined ? deadDep(state, [waitId]) : undefined;
  const base = taskBaseBranch(task);
  const agent = state.workers.findLast((w) => w.taskId === task.id && !w.gone);
  const todos = todoItemView(state, task.id);
  const openCards = openUserWaits(state).filter((w) => w.taskId === task.id).map((w) => w.label);
  const stopped = stopAt(task);
  const answers = new Set(state.userMessages.filter((m) => m.via === "answer").map((m) => m.id));
  return {
    id: task.id,
    title: task.title,
    // A finished task is not Done to the user until they, or the timer, close it.
    stateWord: task.state !== "done" || task.closedAt !== undefined ? task.state : isAnswered(task) ? "Answered" : "Ready for review",
    closed: task.closedAt !== undefined,
    // Whether the process is alive is not in the store, so only a recorded stop is shown.
    ...(agent ? { agent: { id: agent.sessionId, stopped: agent.stoppedAt !== undefined || agent.wantRunning === false } } : {}),
    ...(stopped ? { atStop: { goalId: stopped.id, title: stopped.title, kind: stopped.stop!.kind } } : {}),
    ...(task.hold ? { hold: HOLD_WORD[task.hold.kind] } : {}),
    userInControl: state.workers.some((w) => w.taskId === task.id && !w.gone && w.inControl !== undefined),
    ...(task.noBranch ? { noBranch: true } : {}),
    ...(task.handOver ? { handOver: task.handOver.step } : {}),
    ...(base !== undefined && !task.noBranch ? { base } : {}),
    ...(task.newBranch ? { newBranch: task.newBranch.name } : {}),
    ...(dep ? { waitsFor: dep.title } : {}),
    ...(declared && !declaredDead ? { declaredWaitFor: declared.title } : {}),
    ...(dead ? { waitsForGone: dead.title ?? "" } : {}),
    ...(declaredDead ? { declaredWaitGone: declaredDead.title ?? "" } : {}),
    ...(task.state === "queued" && !dep && !dead && state.lead?.status === "running" && slots.used >= slots.limit ? { noFreeSlot: true } : {}),
    ...(openCards.length > 0 ? { openCards } : {}),
    ...(task.state === "paused" && task.waitingOn !== undefined ? { pausedWaitingOn: task.waitingOn } : {}),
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
    ...(todos ? { todos } : {}),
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
  const reporting = leadReportingDecisions(state);
  const summary = todosSummary(state);
  const usage = slotUsage(state);
  const showTodos = summary.upNext + summary.suggestions > 0 || summary.keepGoing;
  return {
    asOf: clockLabel(now, now),
    ...(state.lead ? { workerMode: state.lead.workerMode } : {}),
    projectDecisions: project
      .slice(0, PROJECT_DECISIONS_SHOWN)
      .map((d) => ({ text: d.text, when: clockLabel(d.at, now) })),
    projectDecisionsMore: Math.max(0, project.length - PROJECT_DECISIONS_SHOWN),
    ...(reporting.length > 0 ? { reportingDecisions: reporting.slice(0, PROJECT_DECISIONS_SHOWN).map((d) => ({ text: d.text, when: clockLabel(d.at, now) })) } : {}),
    ...(showTodos ? { projectTodos: summary } : {}),
    ...(state.lead
      ? {
          slots: {
            used: usage.used,
            limit: usage.limit,
            holders: usage.holders.slice(0, SLOT_HOLDERS_SHOWN).map((h) => {
              const at = lastReportAt(state, h.id);
              return { title: h.title, ...(at !== undefined ? { lastReport: clockLabel(at, now) } : {}) };
            }),
          },
        }
      : {}),
    tasks: tasks.slice(0, STATE_TASKS_MAX).map((t) => taskView(state, t, now, usage)),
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
  // The line was cut to the delivery limit before the block existed, so the block takes only what is left.
  const block = renderLeadStateBlock(view, Math.min(STATE_BLOCK_MAX, MAX_DELIVERY_CHARS - line.text.length - 2));
  log.debug({ kind: line.kind, tasks: view.tasks.length, omitted: view.omitted, chars: block.length }, "lead_state_block");
  return { ...line, text: `${line.text}\n\n${block}` };
}

/** The conversation was given a copy and may hold it or not, as after a compaction. */
export const CUSTOM_INSTRUCTIONS_LOST = "lost";

/** `seen` as in {@link withCustomInstructions}. */
export function customInstructionsAfterCompaction(seen: string | undefined): string | undefined {
  return seen === undefined || seen === NO_CUSTOM_INSTRUCTIONS ? seen : CUSTOM_INSTRUCTIONS_LOST;
}

/** Adds the user's custom instructions, or the note that they are gone, to a
 *  line whose reader has not been given the current copy. `seen` in the result is
 *  what its conversation has been given once it has read the line; absent when
 *  the line carries nothing extra.
 *
 *  Always in front, so the Lead reads last what outranks it: the user's words and
 *  decisions about the work in hand. No agent's text can open a line, so only the
 *  bridge can put a block there. The delivery limit bounds what others can write
 *  into a line and does not count this text. */
export function withCustomInstructions(
  line: LeadQueuedLine,
  current: CustomInstructionsRead,
  seen: string | undefined,
): { line: LeadQueuedLine; seen?: string } {
  if (!current.ok || current.revision === seen) return { line };
  const cleared = current.text === "";
  if (cleared && seen === undefined) return { line };
  const block = cleared ? CUSTOM_INSTRUCTIONS_CLEARED : renderCustomInstructions(current.text);
  return { line: { ...line, text: `${block}\n\n${line.text}` }, seen: current.revision };
}

/** The tasks a restart interrupted, in the order the owner made them. */
export function restartedTaskIds(state: LeadStoreState): string[] {
  return state.tasks
    .filter((t) => (t.state === "working" || t.state === "paused") && t.closedAt === undefined)
    .sort((a, b) => a.order - b.order)
    .map((t) => t.id);
}
