import { afterEach, expect, test } from "bun:test";
import { mkdirSync } from "node:fs";
import { join } from "node:path";
import { sessionFixture } from "./session-fixture";

let cleanups: Array<() => void> = [];
afterEach(() => {
  for (const c of cleanups) c();
  cleanups = [];
});
function fixture() {
  const f = sessionFixture();
  cleanups.push(f.cleanup);
  return f;
}

const worker = (taskId: string, checkoutId?: string) => ({
  tool: "claude-code", mode: "chat" as const, isolation: "worktree" as const,
  leadWorker: { taskId, branch: "lead/a/b", ...(checkoutId ? { checkoutId } : {}) },
});

test("hand_to_fresh reuses the copy and branch", async () => {
  const f = fixture();
  const old = await f.manager.create("W", worker("t1"));
  const checkoutId = f.manager.get(old.id)!.checkoutId!;
  const fresh = await f.manager.create("W2", worker("t1", checkoutId));
  const wire = f.manager.get(fresh.id)!;
  expect(wire.checkoutId).toBe(checkoutId);
  expect(wire.checkoutBranch).toBe("lead/a/b");
  expect(wire.leadTaskId).toBe("t1");
  expect(f.prepared).toHaveLength(1);
  expect(f.manager.chatModeOf(fresh.id)).toBe("acceptEdits");
});

test("hand_to_fresh refuses a copy owned by another task", async () => {
  const f = fixture();
  const old = await f.manager.create("W", worker("t1"));
  const checkoutId = f.manager.get(old.id)!.checkoutId!;
  await expect(f.manager.create("W2", worker("t2", checkoutId))).rejects.toMatchObject({
    code: "WORKTREE_CONFLICT", message: "This copy belongs to another task.",
  });
  const ordinary = await f.manager.create("Mine", { isolation: "worktree" });
  const ordinaryCheckout = f.manager.get(ordinary.id)!.checkoutId!;
  await expect(f.manager.create("W3", worker("t1", ordinaryCheckout))).rejects.toMatchObject({ code: "WORKTREE_CONFLICT" });
  expect(f.manager.get(old.id)?.checkoutId).toBe(checkoutId);
});

test("a missing copy is WORKTREE_MISSING and no row is left", async () => {
  const f = fixture();
  const before = f.manager.list().length;
  await expect(f.manager.create("W", worker("t1", "nope"))).rejects.toMatchObject({ code: "WORKTREE_MISSING" });
  expect(f.manager.list().length).toBe(before);
});

test("restart reuses the row", async () => {
  const f = fixture();
  const row = await f.manager.create("W", worker("t1"));
  const checkoutId = f.manager.get(row.id)!.checkoutId!;
  f.manager.stop(row.id);
  expect(f.manager.get(row.id)).toMatchObject({ id: row.id, checkoutId, leadTaskId: "t1" });
  expect(f.manager.list().filter((s) => s.leadTaskId === "t1")).toHaveLength(1);
  void mkdirSync; void join;
});
