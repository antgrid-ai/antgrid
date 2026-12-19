import { afterEach, expect, test } from "bun:test";
import { mkdirSync } from "node:fs";
import { join } from "node:path";
import { sessionFixture } from "./session-fixture";
import { makeRig, until, working, type Rig } from "./support";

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
  leadWorker: { taskId, branch: "orchestrator/a/b", ...(checkoutId ? { checkoutId } : {}) },
});

test("hand_to_fresh reuses the copy and branch", async () => {
  const f = fixture();
  const old = await f.manager.create("W", worker("t1"));
  const checkoutId = f.manager.get(old.id)!.checkoutId!;
  const fresh = await f.manager.create("W2", worker("t1", checkoutId));
  const wire = f.manager.get(fresh.id)!;
  expect(wire.checkoutId).toBe(checkoutId);
  expect(wire.checkoutBranch).toBe("orchestrator/a/b");
  expect(wire.leadTaskId).toBe("t1");
  expect(f.prepared).toHaveLength(1);
  expect(f.manager.chatModeOf(fresh.id)).toBeUndefined();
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

test("a turn that only read a decisions update is not counted as no progress, and the next idle turn is", async () => {
  const rig: Rig = makeRig();
  cleanups.push(() => rig.cleanup());
  const { id, workerId, taskId } = await working(rig);
  const stall = () => rig.svc.state().tasks[0]!.stall;
  rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "First.", at: Date.now() });
  await until(() => stall().recentProgressKeys.length === 1, "the first key");
  await new Promise((r) => setTimeout(r, 5));

  const msg = rig.svc.state().userMessages.find((m) => m.via === "chat")!;
  const made = await rig.call(id, "record_decision", { taskId, text: "Bug number one first", quote: "fix bug number 1", userMessageId: msg.id });
  expect(made.ok).toBe(true);
  await until(() => rig.injected.some((l) => l.text.includes("The decisions for this task, in the user")), "the update");
  await new Promise((r) => setTimeout(r, 5));
  const second = Date.now();
  rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "Noted.", at: second });
  await until(() => rig.svc.state().workers[0]!.lastReportAt === second, "the second turn");
  expect(stall().noProgressTurnEnds).toBe(0);

  await new Promise((r) => setTimeout(r, 5));
  rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "Nothing more.", at: Date.now() });
  await until(() => stall().noProgressTurnEnds === 1, "the stall count");
});
