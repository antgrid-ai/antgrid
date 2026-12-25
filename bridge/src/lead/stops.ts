import type { LeadGoal, LeadStopKind, LeadTask } from "./contracts";

export const isUnfinishedGoal = (g: Pick<LeadGoal, "state">): boolean => g.state === "open" || g.state === "active";

/** The stop a goal still carries. A dropped goal stops nothing. */
export const unpassedStop = (g: LeadGoal): LeadGoal["stop"] =>
  g.state !== "dropped" && g.stop?.passedAt === undefined ? g.stop : undefined;

/** True while unfinished work follows the goal, which is when a stop on it holds something back. */
export const workFollows = (goals: readonly LeadGoal[], goal: LeadGoal): boolean =>
  goals.slice(goals.findIndex((g) => g.id === goal.id) + 1).some(isUnfinishedGoal);

/** True while a stop on the goal still means something to whoever set it: work follows it, or did until it was dropped.
 *  Goals can be added again, so dropping them first must not make giving up the stop free. */
export const stopStillCounts = (goals: readonly LeadGoal[], goal: LeadGoal): boolean =>
  goals.slice(goals.findIndex((g) => g.id === goal.id) + 1).some((g) => isUnfinishedGoal(g) || (g.state === "dropped" && g.replacedBy === undefined));

/** Where an agent given only the unfinished goals has to stop: before the first of them (`at`, the goal whose stop
 *  that is), and after which of them. A stop on a goal that is done already falls on the unfinished one before it. */
export function stopPlan(goals: readonly LeadGoal[]): { at?: LeadGoal; after: Map<string, LeadStopKind> } {
  const after = new Map<string, LeadStopKind>();
  let at: LeadGoal | undefined;
  let last: LeadGoal | undefined;
  for (const g of goals) {
    if (isUnfinishedGoal(g)) last = g;
    const stop = unpassedStop(g);
    if (!stop || !workFollows(goals, g)) continue;
    if (!last) at ??= g;
    else if (after.get(last.id) !== "user") after.set(last.id, stop.kind);
  }
  return { ...(at ? { at } : {}), after };
}

/** The goal whose stop the task is at now: everything up to it is done, and unfinished work waits behind it.
 *  A cancelled task keeps its goals as they were, but waits for nobody. */
export const stopAt = (task: Pick<LeadTask, "goals" | "state">): LeadGoal | undefined =>
  task.state === "cancelled" ? undefined : stopPlan(task.goals).at;

/** The first stop the task's agent has been told of and may not go past yet, whether or not it is there already. */
export function stopAhead(goals: readonly LeadGoal[]): { goal: LeadGoal; kind: LeadStopKind } | undefined {
  const { at, after } = stopPlan(goals);
  if (at) return { goal: at, kind: at.stop!.kind };
  const goal = goals.find((g) => after.has(g.id));
  return goal ? { goal, kind: after.get(goal.id)! } : undefined;
}

/** The nearest goal before this one with a stop not yet passed. */
export const stopBefore = (goals: readonly LeadGoal[], goalId: string): LeadGoal | undefined =>
  goals.slice(0, goals.findIndex((g) => g.id === goalId)).findLast((g) => unpassedStop(g) !== undefined);
