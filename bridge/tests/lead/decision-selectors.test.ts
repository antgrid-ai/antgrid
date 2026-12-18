import { describe, expect, test } from "bun:test";
import type { LeadStoreState } from "../../src/lead/contracts";
import {
  findLiveDuplicate,
  groundedIn,
  liveDecisionsFor,
  projectDecisions,
  unusedDecisions,
  workersToSync,
} from "../../src/lead/decisions";

type Row = Record<string, unknown>;

const decision = (over: Row = {}): Row => ({
  id: "d", text: "use Redis", quote: "use Redis", sourceMessageId: "m1", scope: "task", taskId: "t1", scopeBy: "lead",
  state: "live", at: 1, ...over,
});

const task = (over: Row = {}): Row => ({ id: "t1", state: "working", order: 0, ...over });
const worker = (over: Row = {}): Row => ({ sessionId: "w1", taskId: "t1", wantRunning: true, ...over });

const store = (over: Row = {}): LeadStoreState =>
  ({ decisions: [], tasks: [task()], workers: [], ...over }) as unknown as LeadStoreState;

describe("liveDecisionsFor", () => {
  test("a task's own decisions come first, newest first, then the project's", () => {
    const s = store({
      decisions: [
        decision({ id: "old", at: 1 }),
        decision({ id: "new", at: 5 }),
        decision({ id: "gone", at: 9, state: "replaced" }),
        decision({ id: "other", at: 9, taskId: "t2" }),
        decision({ id: "p-old", scope: "project", taskId: null, at: 2 }),
        decision({ id: "p-new", scope: "project", taskId: null, at: 7 }),
        decision({ id: "p-undone", scope: "project", taskId: null, at: 8, state: "undone" }),
        decision({ id: "unused", taskId: null, at: 4 }),
      ],
    });
    expect(liveDecisionsFor(s, "t1").map((d) => d.id)).toEqual(["new", "old", "p-new", "p-old"]);
    expect(projectDecisions(s).map((d) => d.id)).toEqual(["p-new", "p-old"]);
    expect(unusedDecisions(s).map((d) => d.id)).toEqual(["unused"]);
  });

  test("two decisions made in the same millisecond keep the later one first", () => {
    const s = store({ decisions: [decision({ id: "a", at: 3 }), decision({ id: "b", at: 3 })] });
    expect(liveDecisionsFor(s, "t1").map((d) => d.id)).toEqual(["b", "a"]);
  });
});

describe("findLiveDuplicate", () => {
  const s = store({ decisions: [decision({ id: "a", quote: "Use  Redis." }), decision({ id: "b", state: "undone", quote: "no cache" })] });
  const cand = { sourceMessageId: "m1", quote: "use redis.", scope: "task" as const, taskId: "t1" };

  test("matches the same message, normalized quote, scope and task", () => {
    expect(findLiveDuplicate(s, cand)?.id).toBe("a");
  });

  test("a different message, scope, task or an ended decision is not a duplicate", () => {
    expect(findLiveDuplicate(s, { ...cand, sourceMessageId: "m2" })).toBeUndefined();
    expect(findLiveDuplicate(s, { ...cand, scope: "project", taskId: null })).toBeUndefined();
    expect(findLiveDuplicate(s, { ...cand, taskId: "t2" })).toBeUndefined();
    expect(findLiveDuplicate(s, { ...cand, quote: "no cache" })).toBeUndefined();
  });
});

describe("groundedIn", () => {
  test("a shared word of four or more characters grounds the text", () => {
    expect(groundedIn("use Redis for sessions", "let's go with redis, it is fast")).toBe(true);
    expect(groundedIn("Cache sessions", "sessions should expire")).toBe(true);
  });

  test("unrelated words and short words do not", () => {
    expect(groundedIn("use Redis", "ok, do it")).toBe(false);
    expect(groundedIn("use it", "do it now")).toBe(false);
    expect(groundedIn("", "anything at all")).toBe(false);
  });

  test("a word must match whole, not as a fragment", () => {
    expect(groundedIn("Redis", "predisposed")).toBe(false);
  });
});

describe("workersToSync", () => {
  const live = [decision({ id: "a" }), decision({ id: "b", at: 2 }), decision({ id: "p", scope: "project", taskId: null })];

  test("a worker that last saw the live set is in sync, in any order", () => {
    const s = store({ decisions: live, workers: [worker({ decisionIdsSent: ["p", "b", "a"] })] });
    expect(workersToSync(s, "all")).toEqual([]);
  });

  test("a worker with a different or no record needs one", () => {
    const stale = store({ decisions: live, workers: [worker({ decisionIdsSent: ["a"] })] });
    expect(workersToSync(stale, "all")).toHaveLength(1);
    const never = store({ decisions: live, workers: [worker()] });
    expect(workersToSync(never, ["t1"])).toHaveLength(1);
    const none = store({ decisions: [], workers: [worker()] });
    expect(workersToSync(none, "all")).toEqual([]);
  });

  test("only running workers of open tasks in the asked set count", () => {
    const s = store({
      decisions: live,
      tasks: [task(), task({ id: "t2", state: "done" }), task({ id: "t3", closedAt: 5 }), task({ id: "t4", state: "cancelled" })],
      workers: [
        worker({ sessionId: "gone", gone: true }),
        worker({ sessionId: "stopped", wantRunning: false }),
        worker({ sessionId: "done", taskId: "t2" }),
        worker({ sessionId: "closed", taskId: "t3" }),
        worker({ sessionId: "cancelled", taskId: "t4" }),
        worker({ sessionId: "orphan", taskId: "nope" }),
        worker({ sessionId: "ok" }),
      ],
    });
    expect(workersToSync(s, "all").map((w) => w.sessionId)).toEqual(["ok"]);
    expect(workersToSync(s, ["t2"])).toEqual([]);
  });
});
