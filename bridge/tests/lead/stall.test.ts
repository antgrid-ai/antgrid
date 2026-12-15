import { expect, test } from "bun:test";
import { PROGRESS_KEY_MEMORY, STALL_TURN_ENDS, type LeadGit, type StallCounter } from "../../src/lead/contracts";
import { progressKey, StallTracker } from "../../src/lead/stall";

const fresh = (): StallCounter => ({ noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] });
const ctx = (over: Partial<{ failed: boolean; asked: boolean; goalDoneSinceStall: boolean }> = {}) => ({
  failed: false, goalDoneSinceStall: false, now: 1000, ...over,
});

/** Feeds keys one turn-end at a time and returns the last step. */
function feed(tracker: StallTracker, start: StallCounter, keys: string[], over = {}) {
  let stall = start;
  let step = "none" as string;
  for (const k of keys) {
    const r = tracker.onTurnEnd(stall, k, ctx(over));
    stall = r.next;
    step = r.step;
  }
  return { stall, step };
}

test("three turn-ends without progress demand a change of course", () => {
  const t = new StallTracker();
  const first = feed(t, fresh(), ["A"]);
  expect(first.step).toBe("progress");
  const r = feed(t, first.stall, ["A", "A", "A"]);
  expect(r.step).toBe("change_course");
  expect(r.stall.stalls).toBe(1);
  expect(r.stall.noProgressTurnEnds).toBe(0);
  expect(r.stall.changeDemandedAt).toBe(1000);
  expect(t.sendGateClosed(r.stall)).toBe(true);
});

test("a changed course lifts the send gate, records the lever, and the next three idle turn-ends raise stuck", () => {
  const t = new StallTracker();
  let s = feed(t, fresh(), ["A", "A", "A", "A"]).stall;
  expect(s.stalls).toBe(1);
  s = t.onCourseChanged(s, "narrow", 2000);
  expect(t.sendGateClosed(s)).toBe(false);
  expect(s.changeDemandedAt).toBeUndefined();
  expect(s.course).toEqual({ lever: "narrow", at: 2000 });
  expect(s.stalls).toBe(1);
  const mid = feed(t, s, ["A", "A"]);
  expect(mid.step).toBe("none");
  const last = feed(t, mid.stall, ["A"]);
  expect(last.step).toBe("stuck");
  expect(last.stall.stalls).toBe(2);
});

test("a changed course does not reset noProgressTurnEnds", () => {
  const t = new StallTracker();
  const s = feed(t, fresh(), ["A", "A", "A", "A", "A"]).stall;
  expect(s.noProgressTurnEnds).toBe(1);
  expect(t.onCourseChanged(s, "fresh_agent", 1).noProgressTurnEnds).toBe(1);
});

test("a key flip-flop A,B,A,B counts as no progress", () => {
  const t = new StallTracker();
  const r = feed(t, fresh(), ["A", "B", "A", "B", "A"]);
  expect(r.step).toBe("change_course");
});

test("limit_hit neither counts nor resets", () => {
  const t = new StallTracker();
  const before = feed(t, fresh(), ["A", "A", "A"]).stall;
  expect(before.noProgressTurnEnds).toBe(2);
  const hit = t.onTurnEnd(before, "A", ctx({ failed: true }));
  expect(hit.step).toBe("none");
  expect(hit.next).toEqual(before);
  const newKey = t.onTurnEnd(before, "Z", ctx({ failed: true }));
  expect(newKey.next).toEqual(before);
});

test("a goal done after stall 1 clears it", () => {
  const t = new StallTracker();
  const stalled = feed(t, fresh(), ["A", "A", "A", "A"]).stall;
  expect(stalled.stalls).toBe(1);
  const r = t.onTurnEnd(stalled, "B", ctx({ goalDoneSinceStall: true }));
  expect(r.step).toBe("progress");
  expect(r.next.stalls).toBe(0);
  expect(r.next.changeDemandedAt).toBeUndefined();
  expect(r.next.course).toBeUndefined();
});

test("a goal done clears the demand and the course together", () => {
  const t = new StallTracker();
  const demanded = feed(t, fresh(), ["A", "A", "A", "A"]).stall;
  expect(demanded.changeDemandedAt).toBe(1000);
  const r = t.onTurnEnd({ ...demanded, course: { lever: "give_missing", at: 5 } }, "B", ctx({ goalDoneSinceStall: true }));
  expect(r.next.stalls).toBe(0);
  expect(r.next.changeDemandedAt).toBeUndefined();
  expect(r.next.course).toBeUndefined();
});

test("progress without a finished goal keeps the stall", () => {
  const t = new StallTracker();
  const stalled = feed(t, fresh(), ["A", "A", "A", "A"]).stall;
  const r = t.onTurnEnd(stalled, "B", ctx());
  expect(r.next.stalls).toBe(1);
  expect(r.next.noProgressTurnEnds).toBe(0);
});

test("only the newest keys are remembered", () => {
  const t = new StallTracker();
  const keys = Array.from({ length: PROGRESS_KEY_MEMORY + 3 }, (_, i) => `k${i}`);
  const r = feed(t, fresh(), keys);
  expect(r.stall.recentProgressKeys).toEqual(keys.slice(-PROGRESS_KEY_MEMORY));
});

test("afterHint returns to stall 1 with a fresh count and keeps the keys", () => {
  const t = new StallTracker();
  const s: StallCounter = { noProgressTurnEnds: 2, stalls: 2, recentProgressKeys: ["A", "B"] };
  expect(t.afterHint(s)).toEqual({ noProgressTurnEnds: 0, stalls: 1, recentProgressKeys: ["A", "B"] });
  expect(STALL_TURN_ENDS).toBe(3);
});

function fakeGit(script: Record<string, string>, calls: string[] = []): LeadGit {
  return async (cwd, args) => {
    calls.push(`${cwd}:${args.join(" ")}`);
    const out = script[`${cwd}:${args.join(" ")}`];
    return out === undefined ? { exitCode: -1, stdout: "", stderr: "" } : { exitCode: 0, stdout: out, stderr: "" };
  };
}

test("progressKey is stable across part order and changes with any input", async () => {
  const script: Record<string, string> = {};
  for (const [dir, tip] of [["/a", "t1"], ["/b", "t2"]] as const) {
    script[`${dir}:rev-parse HEAD`] = tip;
    script[`${dir}:status --porcelain=v1 -uall`] = "";
    script[`${dir}:diff --stat`] = "";
  }
  const parts = [
    { sessionId: "s2", checkoutPath: "/b", base: "main" },
    { sessionId: "s1", checkoutPath: "/a", base: "main" },
  ];
  const k1 = await progressKey(fakeGit(script), parts, 0);
  const k2 = await progressKey(fakeGit(script), [...parts].reverse(), 0);
  expect(k1).toBe(k2);
  expect(k1).toMatch(/^[0-9a-f]{40}$/);
  expect(await progressKey(fakeGit(script), parts, 1)).not.toBe(k1);
  script["/a:status --porcelain=v1 -uall"] = " M x.ts";
  expect(await progressKey(fakeGit(script), parts, 0)).not.toBe(k1);
});

test("a failed git call contributes ? and differs from an empty result", async () => {
  const parts = [{ sessionId: "s1", checkoutPath: "/a", base: "main" }];
  const empty = fakeGit({ "/a:rev-parse HEAD": "t", "/a:status --porcelain=v1 -uall": "", "/a:diff --stat": "" });
  const failing = fakeGit({ "/a:rev-parse HEAD": "t", "/a:diff --stat": "" });
  expect(await progressKey(failing, parts, 0)).not.toBe(await progressKey(empty, parts, 0));
  expect(await progressKey(failing, parts, 0)).toBe(await progressKey(failing, parts, 0));
});

test("a turn that asked the user does not count, and a new key still resets", () => {
  const t = new StallTracker();
  const s = feed(t, fresh(), ["A", "A"]).stall;
  expect(s.noProgressTurnEnds).toBe(1);
  const asked = t.onTurnEnd(s, "A", ctx({ asked: true }));
  expect(asked.step).toBe("none");
  expect(asked.next.noProgressTurnEnds).toBe(1);
  const fresher = t.onTurnEnd(s, "Z", ctx({ asked: true }));
  expect(fresher.step).toBe("progress");
  expect(fresher.next.noProgressTurnEnds).toBe(0);
});
