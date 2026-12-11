import { describe, expect, test } from "bun:test";
import {
  GIT_POLL_TIERS,
  createGitPollCadence,
  noteGitPollResult,
  resetGitPollCadence,
  shouldRunPollTick,
  type GitPollCadence,
} from "../src/git-poll-cadence";

const SLOWEST = GIT_POLL_TIERS.length - 1;

/** Ticks the cadence `count` times and returns how many of them ran, folding
 *  each run's outcome back in exactly the way agent-core's interval does. */
function runTicks(cadence: GitPollCadence, count: number, changed: boolean): number {
  let ran = 0;
  for (let i = 0; i < count; i++) {
    if (!shouldRunPollTick(cadence)) continue;
    ran++;
    noteGitPollResult(cadence, changed);
  }
  return ran;
}

describe("git poll cadence", () => {
  test("an unchanging checkout walks the whole ladder", () => {
    const cadence = createGitPollCadence();
    // The period each poll actually RAN at, i.e. the tier in force before its
    // own result stepped the ladder.
    const tiersSeen: number[] = [];
    for (let i = 0; i < 200; i++) {
      if (!shouldRunPollTick(cadence)) continue;
      tiersSeen.push(GIT_POLL_TIERS[cadence.tierIndex]!);
      noteGitPollResult(cadence, false);
    }
    expect(tiersSeen.slice(0, GIT_POLL_TIERS.length)).toEqual([...GIT_POLL_TIERS]);
  });

  test("the ladder caps at its slowest tier and keeps running there", () => {
    const cadence = createGitPollCadence();
    runTicks(cadence, 500, false);
    expect(cadence.tierIndex).toBe(SLOWEST);
    const slowest = GIT_POLL_TIERS[SLOWEST]!;
    expect(runTicks(cadence, slowest * 10, false)).toBe(10);
  });

  test("shouldRunPollTick runs exactly once per tier period", () => {
    for (let tier = 0; tier < GIT_POLL_TIERS.length; tier++) {
      const cadence = createGitPollCadence();
      // Walk to `tier` and stop noting results, so the period under test is
      // the one this tier prescribes.
      while (cadence.tierIndex < tier) {
        if (shouldRunPollTick(cadence)) noteGitPollResult(cadence, false);
      }
      const period = GIT_POLL_TIERS[tier]!;
      let ran = 0;
      for (let i = 0; i < period; i++) if (shouldRunPollTick(cadence)) ran++;
      expect(ran).toBe(1);
    }
  });

  test("a checkout that keeps moving never leaves the base period", () => {
    const cadence = createGitPollCadence();
    expect(runTicks(cadence, 50, true)).toBe(50);
    expect(cadence.tierIndex).toBe(0);
  });

  test("a change snaps back to the base period from the slowest tier", () => {
    const cadence = createGitPollCadence();
    runTicks(cadence, 500, false);
    expect(cadence.tierIndex).toBe(SLOWEST);

    noteGitPollResult(cadence, true);
    expect(cadence.tierIndex).toBe(0);
    expect(shouldRunPollTick(cadence)).toBe(true);
  });

  test("resetGitPollCadence clears a partially-served skip, mid-tier", () => {
    const cadence = createGitPollCadence();
    runTicks(cadence, 500, false);
    // Part-way through the slowest tier's run of skipped ticks.
    noteGitPollResult(cadence, false);
    expect(shouldRunPollTick(cadence)).toBe(false);
    expect(cadence.skipsLeft).toBeGreaterThan(0);

    resetGitPollCadence(cadence);
    expect(shouldRunPollTick(cadence)).toBe(true);
    expect(cadence.tierIndex).toBe(0);
  });
});
