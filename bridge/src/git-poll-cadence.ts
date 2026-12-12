/**
 * Backoff policy for the periodic `git` backstop poll (`agent-core.ts`).
 *
 * The poll runs only while some client shows the checkout (see
 * `visibleCheckouts` in agent-core.ts); a checkout nobody shows has no timer at
 * all. While shown, watchers and agent turn-ends drive the reads, and the poll
 * only catches what they miss — Windows' recursive watcher drops events under
 * churn — so an unmoving checkout backs off from 10s to 30s.
 *
 * Pure and timer-free on purpose: expressed as skipped ticks of a fixed base
 * interval, the ladder is assertable synchronously, and agent-core's timers
 * keep one `setInterval` per runtime, cleared in one place.
 */

/** Tick multipliers of the base poll period, slowest last. Against the 10s
 *  base these are 10s / 30s. */
export const GIT_POLL_TIERS = [1, 3];

export interface GitPollCadence {
  tierIndex: number;
  /** Ticks still to be swallowed before the next real poll runs. */
  skipsLeft: number;
}

export function createGitPollCadence(): GitPollCadence {
  return { tierIndex: 0, skipsLeft: 0 };
}

/** Whether this tick should actually spawn a refresh. Consumes one skip when
 *  it should not, so a caller must invoke it exactly once per tick. */
export function shouldRunPollTick(cadence: GitPollCadence): boolean {
  if (cadence.skipsLeft > 0) {
    cadence.skipsLeft--;
    return false;
  }
  return true;
}

/** Fold one completed poll into the cadence. A checkout that MOVED goes
 *  straight back to the base period; one that did not steps one tier slower. */
export function noteGitPollResult(cadence: GitPollCadence, changed: boolean): void {
  cadence.tierIndex = changed ? 0 : Math.min(cadence.tierIndex + 1, GIT_POLL_TIERS.length - 1);
  cadence.skipsLeft = GIT_POLL_TIERS[cadence.tierIndex]! - 1;
}

/** Put the cadence back on the base period, effective from the very next tick.
 *  Called by every NON-poll refresh trigger: a checkout that just took a commit
 *  is the likeliest to move again, and is exactly where a slow backstop is
 *  felt. */
export function resetGitPollCadence(cadence: GitPollCadence): void {
  cadence.tierIndex = 0;
  cadence.skipsLeft = 0;
}
