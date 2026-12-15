import type { LeadStoreState, LeadWorker, LeadWorkerMode } from "./contracts";

/** The mode a worker runs in right now. It is computed on every start, resume
 *  and switch rather than stored per worker, so one user choice reaches every
 *  running agent. A task that publishes (Create PR) always asks, and so does
 *  anything the store cannot place: the strictest mode is the safe reading. */
export function workerModeFor(
  state: Pick<LeadStoreState, "lead" | "tasks">,
  worker: Pick<LeadWorker, "taskId">,
): LeadWorkerMode {
  const task = state.tasks.find((t) => t.id === worker.taskId);
  if (!state.lead || !task || task.publishes !== undefined) return "ask";
  return state.lead.workerMode;
}
