import { expect, test } from "bun:test";
import { RUNAWAY_LINES, RUNAWAY_WINDOW_MS } from "../../src/lead/contracts";
import { LeadRunawayGuard } from "../../src/lead/runaway";

function guard() {
  const clock = { t: 1_000_000 };
  const g = new LeadRunawayGuard(undefined, () => clock.t);
  return { g, clock };
}

test("eight lines in two minutes refuse the ninth", () => {
  const { g, clock } = guard();
  for (let i = 0; i < RUNAWAY_LINES; i++) {
    expect(g.check("t1", "w1", `line ${i}`)).toBeNull();
    g.recordAutoReply("t1", "w1", `line ${i}`);
    clock.t += 1_000;
  }
  expect(g.countInWindow("t1")).toBe(RUNAWAY_LINES);
  expect(g.check("t1", "w1", "line 9")).not.toBeNull();
});

test("lines older than the window stop counting", () => {
  const { g, clock } = guard();
  for (let i = 0; i < RUNAWAY_LINES; i++) g.recordAutoReply("t1", "w1", `line ${i}`);
  clock.t += RUNAWAY_WINDOW_MS + 1;
  expect(g.countInWindow("t1")).toBe(0);
  expect(g.check("t1", "w1", "fresh line")).toBeNull();
});

test("the window is per task", () => {
  const { g } = guard();
  for (let i = 0; i < RUNAWAY_LINES; i++) g.recordAutoReply("t1", "w1", `line ${i}`);
  expect(g.check("t2", "w2", "line")).toBeNull();
});

test("the same line twice is a circular exchange", () => {
  const { g } = guard();
  g.recordAutoReply("t1", "w1", "run the tests");
  expect(g.check("t1", "w1", "run the tests")).toContain("circular");
  expect(g.check("t1", "w1", "something else")).toBeNull();
});

test("release clears the window and the per-worker guard", () => {
  const { g } = guard();
  for (let i = 0; i < RUNAWAY_LINES; i++) g.recordAutoReply("t1", "w1", `line ${i}`);
  expect(g.check("t1", "w1", "line 0")).not.toBeNull();
  g.release("t1", ["w1"]);
  expect(g.countInWindow("t1")).toBe(0);
  expect(g.check("t1", "w1", "line 0")).toBeNull();
});

test("progress does not forgive a repeated line", () => {
  const { g } = guard();
  g.recordAutoReply("t1", "w1", "same");
  g.recordProgress("w1");
  expect(g.check("t1", "w1", "same")).not.toBeNull();
});
