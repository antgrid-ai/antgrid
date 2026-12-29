// How a worker's turn ended, in the terms the Lead and the owner need. The
// outcome routes stall counting and escalation; no gate may read it to allow
// anything.

import type { AgentError } from "../protocol";
import { classifyTurnEndError } from "../turn-end-classify";
import { DAY_MS, type WorkerTurnEndInfo } from "./contracts";

export type TurnOutcomeKind =
  | "finished"
  | "cancelled"
  | "usage_limit"
  | "outage"
  | "sign_in"
  | "context_full"
  | "content_filter"
  | "unknown";

export const FAILURE_EXCERPT_CHARS = 200;

export interface TurnOutcome {
  kind: TurnOutcomeKind;
  failed: boolean;
  resetsAt?: number;
  excerpt?: string;
}

const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

function excerptOf(message: unknown): string | undefined {
  if (typeof message !== "string") return undefined;
  const s = message.replace(/\s+/g, " ").trim();
  return s ? s.slice(0, FAILURE_EXCERPT_CHARS) : undefined;
}

export function turnOutcome(info: WorkerTurnEndInfo): TurnOutcome {
  if (info.stopReason === "cancelled") return { kind: "cancelled", failed: false };
  if (info.stopReason !== "error") return { kind: "finished", failed: false };

  const raw = info.error && typeof info.error === "object" ? (info.error as Record<string, unknown>) : undefined;
  const category = typeof raw?.category === "string" ? raw.category : undefined;
  const excerpt = excerptOf(raw?.message);
  const withText = (o: Omit<TurnOutcome, "failed">): TurnOutcome => ({
    ...o,
    failed: true,
    ...(excerpt ? { excerpt } : {}),
  });
  if (!raw || category === undefined) return withText({ kind: "unknown" });

  const error = {
    category,
    message: typeof raw.message === "string" ? raw.message : "",
    ...(typeof raw.retryAfterMs === "number" ? { retryAfterMs: raw.retryAfterMs } : {}),
  } as AgentError;
  const cls = classifyTurnEndError(error, info.at);
  if (cls?.kind === "limit_hit") {
    return withText({ kind: "usage_limit", ...(cls.resetsAt !== undefined ? { resetsAt: cls.resetsAt } : {}) });
  }
  if (cls?.kind === "turn_failed") return withText({ kind: "outage" });
  if (category === "auth") return withText({ kind: "sign_in" });
  if (category === "context_overflow") return withText({ kind: "context_full" });
  if (category === "content_filter") return withText({ kind: "content_filter" });
  if (category === "aborted") return withText({ kind: "cancelled" });
  return withText({ kind: "unknown" });
}

/** Only these need the owner. A wait fixes a limit or an outage, a cancel
 *  was someone's choice, and a full context is the Lead's to handle with a
 *  fresh agent. */
export function escalatesToUser(o: Pick<TurnOutcome, "kind">): boolean {
  return o.kind === "sign_in" || o.kind === "content_filter" || o.kind === "unknown";
}

const pad = (n: number): string => String(n).padStart(2, "0");

function formatClock(d: Date, withDate: boolean): string {
  const hm = `${pad(d.getHours())}:${pad(d.getMinutes())}`;
  return withDate ? `${d.getDate()} ${MONTHS[d.getMonth()]} ${hm}` : hm;
}

/** Local time, with the date once the moment is a day or more from `now`
 *  in either direction. */
export function clockLabel(ms: number, now: number): string {
  return formatClock(new Date(ms), Math.abs(now - ms) >= DAY_MS);
}

export function turnOutcomeLabel(o: TurnOutcome, now: number): string {
  switch (o.kind) {
    case "finished":
      return "finished";
    case "cancelled":
      return "cancelled";
    case "usage_limit": {
      if (o.resetsAt === undefined) return "failed: usage limit, no reset time given";
      const minutes = Math.max(1, Math.ceil((o.resetsAt - now) / 60_000));
      const when = formatClock(new Date(o.resetsAt), o.resetsAt - now >= DAY_MS);
      return `failed: usage limit, resets ${when} (in ${minutes} min)`;
    }
    case "outage":
      return "failed: service unavailable";
    case "sign_in":
      return "failed: sign-in";
    case "context_full":
      return "failed: context full";
    case "content_filter":
      return "failed: blocked by content filter";
    default:
      return "failed: error";
  }
}
