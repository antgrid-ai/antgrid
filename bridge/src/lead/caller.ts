import { timingSafeEqual } from "node:crypto";
import { LeadRefusal, type LeadRowFields } from "./contracts";

export interface LeadCaller {
  projectId: string;
  leadSessionId: string;
  runId: string;
}

export interface LeadCallerDeps {
  projectId: string;
  session(id: string): (LeadRowFields & { archived?: boolean }) | undefined;
  /** Side-effect free: see `SessionManager.isLiveRun`. */
  isLiveRun(id: string, runId: string): boolean;
  /** The store's current lead row, absent once the lead is closed. */
  leadSessionId(): string | undefined;
  /** The current run's secret, held in memory only. */
  toolSecret(leadSessionId: string): { secret: string; runId: string } | undefined;
}

const NOT_THE_LEAD = "This tool is only for this project's orchestrator.";

/**
 * Turns the claimed terminal and per-run secret of a `/lead/tool` call into the
 * live lead run behind it, or refuses. Every refusal is the same sentence so a
 * probing caller learns nothing about which clause failed.
 *
 * The run id alone is not the credential: it is stamped into every session's
 * environment, including lead-made workers'. The secret reaches only the
 * lead's own tool process.
 */
export function resolveLeadCaller(
  deps: LeadCallerDeps,
  terminalId: string | undefined,
  secret: unknown,
): LeadCaller {
  const refuse = (): never => {
    throw new LeadRefusal("NOT_THE_LEAD", NOT_THE_LEAD);
  };
  if (!terminalId || typeof secret !== "string" || secret.length === 0) return refuse();
  const row = deps.session(terminalId);
  if (!row || row.archived || row.role !== "lead") return refuse();
  if (terminalId !== deps.leadSessionId()) return refuse();
  const stored = deps.toolSecret(terminalId);
  if (!stored) return refuse();
  const given = Buffer.from(secret);
  const want = Buffer.from(stored.secret);
  if (given.length !== want.length || !timingSafeEqual(given, want)) return refuse();
  if (!deps.isLiveRun(terminalId, stored.runId)) return refuse();
  return { projectId: deps.projectId, leadSessionId: terminalId, runId: stored.runId };
}
