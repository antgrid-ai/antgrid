import { rollupWorkStatus, type WorkStatusState } from "../work-status";
import type { WorkStatus } from "../protocol";

/** At least `attention` while the Lead has something waiting on the user. */
export function leadRollupStatus(
  status: WorkStatus | undefined,
  lead: { needsYou: number } | undefined,
): WorkStatus | undefined {
  if (!lead || lead.needsYou <= 0) return status;
  return rollupWorkStatus([status ?? "done", "attention"]);
}

export interface HiddenRollup {
  status: WorkStatus;
  runningCount: number;
  sessionStatuses: Map<string, WorkStatus>;
}

/** The advertised view of a reduction with the Lead's own rows taken out: workers
 *  are not shown as sessions, so they must not paint the project row either. */
export function hiddenRollup(work: WorkStatusState, hidden: (sessionId: string) => boolean): HiddenRollup {
  const sessionStatuses = new Map<string, WorkStatus>();
  for (const [id, s] of work.sessionStatuses) if (!hidden(id)) sessionStatuses.set(id, s);
  let runningCount = 0;
  for (const id of work.runningSessions) if (!hidden(id)) runningCount++;
  return { status: rollupWorkStatus(sessionStatuses.values()), runningCount, sessionStatuses };
}
