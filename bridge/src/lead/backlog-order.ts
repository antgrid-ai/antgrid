// Where a backlog item stands. Pure reads of the store: nothing here writes,
// starts or asks, so the state block and the command handlers agree on what
// "open", "ready" and "waiting" mean.

import type { LeadStoreState, LeadTask } from "./contracts";

const byOrder = (a: LeadTask, b: LeadTask): number => a.order - b.order;

/** A draft that sits in the backlog rather than the card list: confirmed, a
 *  suggestion the owner has not answered, or an item the Lead or an agent added
 *  that the owner has not confirmed yet. The wire uses this same test, so the
 *  positions it sends are the ranks the move commands read. */
export function isOpenItem(t: LeadTask): boolean {
  const b = t.backlog;
  if (t.state !== "draft" || t.closedAt !== undefined || !b) return false;
  return b.confirmed !== undefined || b.suggested !== undefined || b.source !== "user";
}

const isSuggestion = (t: LeadTask): boolean => t.backlog?.suggested !== undefined && t.backlog.confirmed === undefined;

export function openBacklogItems(state: Pick<LeadStoreState, "tasks">): LeadTask[] {
  return state.tasks.filter(isOpenItem).sort(byOrder);
}

function placed(state: Pick<LeadStoreState, "tasks">): LeadTask[] {
  return openBacklogItems(state).filter((t) => !isSuggestion(t));
}

/** 1-based rank among the items that are not suggestions; 0 for a suggestion
 *  and for a task that is not an open item. */
export function positionOf(state: Pick<LeadStoreState, "tasks">, taskId: string): number {
  const i = placed(state).findIndex((t) => t.id === taskId);
  return i === -1 ? 0 : i + 1;
}

function dependency(state: Pick<LeadStoreState, "tasks">, id: string): LeadTask | undefined {
  return state.tasks.find((t) => t.id === id);
}

/** A cancelled or dropped dependency never counts as done: its dependent
 *  stays waiting until the owner or the Lead removes the dependency. */
export function depsDone(state: Pick<LeadStoreState, "tasks">, task: Pick<LeadTask, "afterTaskIds">): boolean {
  return task.afterTaskIds.every((id) => dependency(state, id)?.state === "done");
}

export function firstUnfinishedDep(
  state: Pick<LeadStoreState, "tasks">,
  task: Pick<LeadTask, "afterTaskIds">,
): LeadTask | undefined {
  for (const id of task.afterTaskIds) {
    const dep = dependency(state, id);
    if (dep && dep.state !== "done") return dep;
  }
  return undefined;
}

/** A suggestion the owner added carries `confirmed`, so it is ready like any
 *  other confirmed item whether or not its `suggested` mark was kept. */
export function itemReady(state: Pick<LeadStoreState, "tasks">, task: LeadTask): boolean {
  const b = task.backlog;
  return b !== undefined && b.confirmed !== undefined && b.needsOk === undefined && depsDone(state, task);
}

export function readyItems(state: Pick<LeadStoreState, "tasks">): LeadTask[] {
  return openBacklogItems(state).filter((t) => itemReady(state, t));
}

type CardState = Pick<LeadStoreState, "tasks" | "needsYou" | "approvals">;

/** Only a card on the item, or on work it waits for directly or not, holds it:
 *  a card on another task or on the chat, or one waiting on the Lead, does not. */
export function heldByCard(state: CardState, candidate: LeadTask): boolean {
  const closure = new Set<string>([candidate.id]);
  const stack = [...candidate.afterTaskIds];
  while (stack.length > 0) {
    const id = stack.pop()!;
    if (closure.has(id)) continue;
    closure.add(id);
    stack.push(...(dependency(state, id)?.afterTaskIds ?? []));
  }
  const rowHit = state.needsYou.some(
    (n) => n.resolvedAt === undefined && n.waitsOn !== "lead" && n.taskId !== null && closure.has(n.taskId),
  );
  return rowHit || state.approvals.some((a) => a.state === "open" && a.taskId !== null && closure.has(a.taskId));
}

/** What keep going may start, before its on/off switch and the Lead's state are checked. */
export function keepGoingCandidates(state: CardState): LeadTask[] {
  return readyItems(state).filter((t) => !heldByCard(state, t));
}

/**
 * Keep going waits for the owner only when it has nothing it could start: the
 * Lead is down, or no ready item is free and some item is held by a card. A
 * ready item that is free means it is still moving, whatever else is open.
 */
export function keepGoingWaits(state: CardState & Pick<LeadStoreState, "backlog">, leadUp: boolean): boolean {
  if (!state.backlog.keepGoing) return false;
  const candidates = openBacklogItems(state).filter((t) => t.backlog!.confirmed !== undefined && t.backlog!.needsOk === undefined);
  if (candidates.length === 0) return false;
  if (!leadUp) return true;
  if (keepGoingCandidates(state).length > 0) return false;
  return candidates.some((t) => heldByCard(state, t));
}

export function backlogSummary(state: Pick<LeadStoreState, "tasks" | "backlog">): {
  running: number;
  upNext: number;
  suggestions: number;
  keepGoing: boolean;
} {
  const items = openBacklogItems(state);
  const suggestions = items.filter(isSuggestion).length;
  return {
    running: state.tasks.filter((t) => t.state === "working").length,
    upNext: items.length - suggestions,
    suggestions,
    keepGoing: state.backlog.keepGoing,
  };
}

export function backlogItemView(
  state: Pick<LeadStoreState, "tasks">,
  taskId: string,
): { position: number; open: number; next?: string; needsOk: boolean } | undefined {
  const task = state.tasks.find((t) => t.id === taskId);
  if (!task || !isOpenItem(task) || isSuggestion(task)) return undefined;
  const next = readyItems(state).find((t) => t.id !== taskId);
  return {
    position: positionOf(state, taskId),
    open: placed(state).length,
    ...(next ? { next: next.title } : {}),
    needsOk: task.backlog?.needsOk !== undefined,
  };
}
