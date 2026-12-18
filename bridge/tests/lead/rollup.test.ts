import { expect, test } from "bun:test";
import { hiddenRollup, leadRollupStatus } from "../../src/lead/rollup";
import { initialWorkStatus, reduceWorkStatus, rollupWorkStatus } from "../../src/work-status";
import type { AbMessage } from "../../src/protocol";

function entry(id: string) {
  return { id, name: id, createdAt: 0, lastUsedAt: 0, archived: false, running: true };
}
function sessionsOf(...ids: string[]): AbMessage {
  return { id: "m", timestamp: 0, type: "session:updated", sessions: ids.map(entry) } as any;
}
function push(notificationType: string, sessionId: string): AbMessage {
  return { id: "m", timestamp: 0, type: "notification:push", notificationType, sessionId } as any;
}

test("hidden sessions leave the rollup, the count and the map", () => {
  let s = reduceWorkStatus(initialWorkStatus, sessionsOf("w1", "s1"));
  s = reduceWorkStatus(s, push("question", "w1"));
  expect(s.sessionStatuses.get("w1")).toBe("attention");
  const r = hiddenRollup(s, (id) => id === "w1");
  expect(r.status).not.toBe("attention");
  expect(r.runningCount).toBe(1);
  expect([...r.sessionStatuses.keys()]).toEqual(["s1"]);
});

test("nothing hidden matches the reduction", () => {
  let s = reduceWorkStatus(initialWorkStatus, sessionsOf("a", "b"));
  s = reduceWorkStatus(s, push("question", "a"));
  const r = hiddenRollup(s, () => false);
  expect(r.status).toBe(s.status);
  expect(r.runningCount).toBe(s.runningSessions.size);
  expect([...r.sessionStatuses]).toEqual([...s.sessionStatuses]);
});

test("a waiting lead raises the rollup to attention", () => {
  expect(leadRollupStatus("working", { needsYou: 1 })).toBe("attention");
  expect(leadRollupStatus("error", { needsYou: 0 })).toBe("error");
  expect(leadRollupStatus(undefined, undefined)).toBeUndefined();
  expect(leadRollupStatus(undefined, { needsYou: 2 })).toBe("attention");
});

test("rollupWorkStatus of nothing is done and ranks attention first", () => {
  expect(rollupWorkStatus([])).toBe("done");
  expect(rollupWorkStatus(["working", "attention", "error"])).toBe("attention");
});
