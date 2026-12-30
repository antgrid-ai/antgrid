import { expect, test } from "bun:test";
import { PROGRESS_KEY_MEMORY, STALL_TURN_ENDS, type LeadGit, type StallCounter } from "../../src/lead/contracts";
import { BackgroundWaits, progressKey, StallTracker } from "../../src/lead/stall";

const fresh = (): StallCounter => ({ noProgressTurnEnds: 0, recentProgressKeys: [] });
const ctx = (over: Partial<{ failed: boolean; asked: boolean }> = {}) => ({ failed: false, now: 1000, ...over });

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

test("three turn-ends without progress tell the Lead once and gate nothing", () => {
  const t = new StallTracker();
  const first = feed(t, fresh(), ["A"]);
  expect(first.step).toBe("progress");
  const r = feed(t, first.stall, ["A", "A", "A"]);
  expect(r.step).toBe("no_progress");
  expect(r.stall.noProgressTurnEnds).toBe(0);
  expect(r.stall.toldAt).toBe(1000);
  expect(STALL_TURN_ENDS).toBe(3);
});

test("the notice repeats only after another full run of idle turn-ends", () => {
  const t = new StallTracker();
  const told = feed(t, fresh(), ["A", "A", "A", "A"]).stall;
  const mid = feed(t, told, ["A", "A"]);
  expect(mid.step).toBe("none");
  expect(feed(t, mid.stall, ["A"]).step).toBe("no_progress");
});

test("progress clears the notice and restarts the count", () => {
  const t = new StallTracker();
  const told = feed(t, fresh(), ["A", "A", "A", "A"]).stall;
  expect(told.toldAt).toBe(1000);
  const r = t.onTurnEnd(told, "B", ctx());
  expect(r.step).toBe("progress");
  expect(r.next.toldAt).toBeUndefined();
  expect(r.next.noProgressTurnEnds).toBe(0);
});

test("a key flip-flop A,B,A,B counts as no progress", () => {
  const t = new StallTracker();
  const r = feed(t, fresh(), ["A", "B", "A", "B", "A"]);
  expect(r.step).toBe("no_progress");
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

test("only the newest keys are remembered", () => {
  const t = new StallTracker();
  const keys = Array.from({ length: PROGRESS_KEY_MEMORY + 3 }, (_, i) => `k${i}`);
  const r = feed(t, fresh(), keys);
  expect(r.stall.recentProgressKeys).toEqual(keys.slice(-PROGRESS_KEY_MEMORY));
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

test("a turn waits while background work it launched is still finishing, piece by piece", () => {
  const w = new BackgroundWaits();
  expect(w.onTurnEnd("s")).toBe(false);
  w.onTasks("s", ["a"]);
  w.onTasks("s", ["a", "b"]);
  expect(w.onTurnEnd("s")).toBe(true);
  w.onTasks("s", ["b"]);
  expect(w.onTurnEnd("s")).toBe(true);
  w.onTasks("s", []);
  expect(w.onTurnEnd("s")).toBe(false);
  // Started and finished within one turn: nothing is left to wait for.
  w.onTasks("s", ["c"]);
  w.onTasks("s", []);
  expect(w.onTurnEnd("s")).toBe(false);
});

test("work that just keeps running excuses only the turn that started it", () => {
  const w = new BackgroundWaits();
  w.onTasks("s", ["server"]);
  expect(w.onTurnEnd("s")).toBe(true);
  w.onTasks("s", ["server"]);
  expect(w.onTurnEnd("s")).toBe(false);
  expect(w.onTurnEnd("other")).toBe(false);
  // A test run started and finished within the turn, beside the server.
  w.onTasks("s", ["server", "tests"]);
  w.onTasks("s", ["server"]);
  expect(w.onTurnEnd("s")).toBe(false);
});

test("a project worker's progress key ignores the shared folder and follows its own report", async () => {
  let calls = 0;
  const git: LeadGit = async () => { calls += 1; return { exitCode: 0, stdout: `edit-${calls}`, stderr: "" } as never; };
  const part = (projectReport: string) => [{ sessionId: "s", checkoutPath: "/proj", base: "", projectReport }];
  const a = await progressKey(git, part("Fixed it.\nNow: done"), 0);
  const b = await progressKey(git, part("Fixed   it.\nNow: done"), 0);
  const c = await progressKey(git, part("Something new"), 0);
  expect(calls).toBe(0);
  expect(a).toBe(b);
  expect(a).not.toBe(c);
});
