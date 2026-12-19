// bridge/src/turn-end-classify.ts
import type { AgentError } from "./protocol";

/** A turn-end error that a wait can fix, classified; null when it cannot. */
export type TurnEndClass = {
  kind: "limit_hit" | "turn_failed";
  errorClass?: string;
  resetsAt?: number;
};

/**
 * Map a normalized turn-end error onto a turn-end class, or null when the
 * failure is not one a wait can fix (auth, context overflow, a user abort) —
 * those keep the plain `turn_end` path so the plain turn_end path still handles them.
 *
 * Pure: `now` is passed in so the caller owns the clock.
 */
export function classifyTurnEndError(error: AgentError, now: number): TurnEndClass | null {
  switch (error.category) {
    case "rate_limited":
    case "quota_exceeded":
      return {
        kind: "limit_hit",
        errorClass: error.category,
        ...(typeof error.retryAfterMs === "number"
          ? { resetsAt: now + error.retryAfterMs }
          : {}),
      };
    case "server_error":
    case "network":
      // No resetsAt: an outage has no announced end, so the engine's backoff
      // series decides the wait rather than a provider hint about a limit.
      return { kind: "turn_failed", errorClass: error.category };
    default:
      return null;
  }
}
