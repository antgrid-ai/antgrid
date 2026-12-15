import type { LeadStoreState, LeadWorker, LeadWorkerMode } from "./contracts";

/** The mode a worker runs in right now. It is computed on every start, resume
 *  and switch rather than stored per worker, so one user choice reaches every
 *  running agent. Anything the store cannot place reads as the vendor's own
 *  default, which asks before it acts: the safe reading. */
export function workerModeFor(
  state: Pick<LeadStoreState, "lead" | "tasks">,
  worker: Pick<LeadWorker, "taskId">,
): LeadWorkerMode {
  const task = state.tasks.find((t) => t.id === worker.taskId);
  if (!state.lead || !task) return "default";
  return state.lead.workerMode;
}
