// Which of the owner's decisions are in force. Pure reads of the store; the
// commands that record, replace and end decisions live in commands/decisions.ts.

import { normalizeForCitation } from "../safety/evidence";
import type { LeadDecision, LeadStoreState, LeadWorker } from "./contracts";

type Decisions = Pick<LeadStoreState, "decisions">;

const live = (d: LeadDecision): boolean => d.state === "live";

/** Newest first; the later row wins a tie so two decisions made in the same
 *  millisecond keep their recording order, reversed. */
function newestFirst(list: readonly LeadDecision[]): LeadDecision[] {
  return list.map((d, i) => ({ d, i })).sort((a, b) => b.d.at - a.d.at || b.i - a.i).map((x) => x.d);
}

export function projectDecisions(state: Decisions): LeadDecision[] {
  return newestFirst(state.decisions.filter((d) => live(d) && d.scope === "project"));
}

/** Live decisions about how the Lead reports to the user. They are never sent to an agent. */
export function leadReportingDecisions(state: Decisions): LeadDecision[] {
  return newestFirst(state.decisions.filter((d) => live(d) && d.scope === "lead"));
}

/** Live task-scope decisions that no task holds yet. */
export function unusedDecisions(state: Decisions): LeadDecision[] {
  return newestFirst(state.decisions.filter((d) => live(d) && d.scope === "task" && d.taskId === null));
}

/** What a task's agent must follow: its own decisions first, then the project's. */
export function liveDecisionsFor(state: Decisions, taskId: string): LeadDecision[] {
  return [
    ...newestFirst(state.decisions.filter((d) => live(d) && d.scope === "task" && d.taskId === taskId)),
    ...projectDecisions(state),
  ];
}

export function findLiveDuplicate(
  state: Decisions,
  c: Pick<LeadDecision, "sourceMessageId" | "quote" | "scope" | "taskId">,
): LeadDecision | undefined {
  const quote = normalizeForCitation(c.quote);
  return state.decisions.find(
    (d) =>
      live(d) &&
      d.sourceMessageId === c.sourceMessageId &&
      d.scope === c.scope &&
      d.taskId === c.taskId &&
      normalizeForCitation(d.quote) === quote,
  );
}

const WORD = /[\p{L}\p{N}]{4,}/gu;

/** True when the Lead's text shares at least one real word with the owner's
 *  quote. A guard against a decision whose text has nothing to do with the words
 *  it cites; it does not judge meaning. */
export function groundedIn(text: string, quote: string): boolean {
  const words = new Set(normalizeForCitation(quote).match(WORD) ?? []);
  return (normalizeForCitation(text).match(WORD) ?? []).some((w) => words.has(w));
}

const sameIds = (a: readonly string[], b: readonly string[]): boolean => {
  if (a.length !== b.length) return false;
  const x = [...a].sort();
  const y = [...b].sort();
  return x.every((id, i) => id === y[i]);
};

/** Running agents of open tasks whose last decisions message is not what is in
 *  force now. */
export function workersToSync(
  state: Pick<LeadStoreState, "decisions" | "tasks" | "workers">,
  taskIds: readonly string[] | "all",
): LeadWorker[] {
  const wanted = taskIds === "all" ? undefined : new Set(taskIds);
  return state.workers.filter((w) => {
    if (w.gone || !w.wantRunning) return false;
    if (wanted && !wanted.has(w.taskId)) return false;
    const task = state.tasks.find((t) => t.id === w.taskId);
    if (!task || task.closedAt !== undefined || task.state === "done" || task.state === "cancelled") return false;
    return !sameIds(
      w.decisionIdsSent ?? [],
      liveDecisionsFor(state, task.id).map((d) => d.id),
    );
  });
}
