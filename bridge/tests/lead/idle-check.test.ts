import { afterEach, describe, expect, test } from "bun:test";
import { runIdleCheck } from "../../src/lead/commands/idle-check";
import { makeRig, until, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

type Ctx = Parameters<typeof runIdleCheck>[0] & { mutate(fn: (d: any) => void): Promise<void>; idleTold: Set<string> };
const ctxOf = (r: Rig): Ctx => (r.svc as unknown as { ctx: Ctx }).ctx;
const told = (r: Rig) => r.injected.filter((l) => l.text.includes("has nothing running")).length;

async function idleRig() {
  rig = makeRig();
  const w = await working(rig);
  // The worker is stopped and nothing else covers the task.
  rig.rows.get(w.workerId)!.running = false;
  await ctxOf(rig).mutate((d) => { d.workers[0].wantRunning = false; });
  return w;
}

describe("the idle check", () => {
  test("tells the lead once that a working task has nothing running", async () => {
    const { taskId } = await idleRig();
    runIdleCheck(ctxOf(rig));
    await until(() => told(rig) === 1, "the idle line");
    runIdleCheck(ctxOf(rig));
    expect(ctxOf(rig).idleTold.has(taskId)).toBe(true);
    await new Promise((r) => setTimeout(r, 30));
    expect(told(rig)).toBe(1);
  });

  test("stays quiet while a wake is set", async () => {
    await idleRig();
    await ctxOf(rig).mutate((d) => { d.tasks[0].wake = { dueAt: Date.now() + 1e6, note: "x", setAt: Date.now() }; });
    runIdleCheck(ctxOf(rig));
    await new Promise((r) => setTimeout(r, 30));
    expect(told(rig)).toBe(0);
  });

  test("stays quiet while the task is held or has an open approval or question", async () => {
    await idleRig();
    await ctxOf(rig).mutate((d) => { d.tasks[0].hold = { kind: "lead_stopped", since: 1 }; });
    runIdleCheck(ctxOf(rig));
    await new Promise((r) => setTimeout(r, 30));
    expect(told(rig)).toBe(0);
  });

  test("stays quiet while the task waits to take over a session of the user's", async () => {
    const { taskId } = await idleRig();
    const step = (step: "planned" | "waiting") => ctxOf(rig).mutate((d) => {
      d.tasks[0].handOver = { sessionId: "u1", name: "Mine", tool: "claude-code", step, since: 1 };
    });
    // The session still replies, so nothing takes it over meanwhile.
    rig.deliverable = new Set([rig.svc.state().lead!.sessionId]);
    rig.rows.set("u1", { id: "u1", running: true } as never);
    await step("waiting");
    runIdleCheck(ctxOf(rig));
    await new Promise((r) => setTimeout(r, 30));
    expect(told(rig)).toBe(0);
    await step("planned");
    runIdleCheck(ctxOf(rig));
    await until(() => told(rig) === 1, "the idle line");
    expect(ctxOf(rig).idleTold.has(taskId)).toBe(true);
  });

  test("stays quiet while a worker is mid-turn", async () => {
    const w = await working((rig = makeRig()));
    rig.deliverable = new Set();
    runIdleCheck(ctxOf(rig));
    await new Promise((r) => setTimeout(r, 30));
    expect(rig.svc.state().workers[0]!.sessionId).toBe(w.workerId);
    expect(told(rig)).toBe(0);
  });

  test("never writes history and starts nothing", async () => {
    await idleRig();
    const before = rig.svc.state().tasks[0]!.history.length;
    const started = rig.started.length;
    runIdleCheck(ctxOf(rig));
    await new Promise((r) => setTimeout(r, 30));
    expect(rig.svc.state().tasks[0]!.history.length).toBe(before);
    expect(rig.started.length).toBe(started);
  });

  test("tells again once something changed and the task is idle again", async () => {
    const { id, taskId } = await idleRig();
    runIdleCheck(ctxOf(rig));
    await until(() => told(rig) === 1, "the first idle line");
    await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 5, note: "x" });
    expect(ctxOf(rig).idleTold.has(taskId)).toBe(false);
    await rig.call(id, "wake_me", { op: "clear", taskId });
    runIdleCheck(ctxOf(rig));
    await until(() => told(rig) === 2, "the second idle line");
  });

  test("stays quiet while a line waits for the lead, or the lead is unavailable", async () => {
    const { id } = await idleRig();
    rig.deliverable = new Set();
    (ctxOf(rig) as unknown as { queueLead(k: string, t: string, ids: string[]): void }).queueLead("lead-event", "pending", [rig.svc.state().tasks[0]!.id]);
    runIdleCheck(ctxOf(rig));
    rig.deliverable = "all";
    rig.svc.drainOutbox();
    expect(told(rig)).toBe(0);
    rig.svc.onLeadTurnEnding(id, { stopReason: "error", error: { category: "rate_limited", message: "x", retryable: false }, at: Date.now() } as never);
    runIdleCheck(ctxOf(rig));
    await new Promise((r) => setTimeout(r, 30));
    expect(told(rig)).toBe(0);
  });

  test("a finished lead turn runs it", async () => {
    const { id } = await idleRig();
    rig.svc.onLeadTurnEnding(id, { stopReason: "end_turn", at: Date.now() } as never);
    await until(() => told(rig) === 1, "the idle line");
  });
});
