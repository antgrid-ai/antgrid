import { afterEach, describe, expect, test } from "bun:test";
import type { LeadService } from "../../src/lead/service";
import { fireDueWakes, wakeMe } from "../../src/lead/commands/wake";
import { LOCAL, makeRig, restartedService, stopEverything, until, working, type Rig } from "./support";

let rig: Rig;
let clock = 1_000_000;
let extras: LeadService[] = [];
afterEach(async () => {
  // A restarted service sweeps with git in the background; the repo cannot be removed under it on Windows.
  for (const s of extras) {
    await s.sweeping;
    s.dispose();
  }
  extras = [];
  rig?.cleanup();
});

type Ctx = Parameters<typeof fireDueWakes>[0];
const ctxOf = (r: Rig): Ctx => (r.svc as unknown as { ctx: Ctx }).ctx;
const task = (r: Rig) => r.svc.state().tasks[0]!;
const leadLines = (r: Rig) => r.injected.filter((l) => l.kind === "lead-event").map((l) => l.text).join("\n");

async function workingRig() {
  clock = 1_000_000;
  rig = makeRig({ now: () => clock });
  return working(rig);
}

describe("wake_me", () => {
  test("sets, replaces and clears one wake per task", async () => {
    const { id, taskId } = await workingRig();
    const set = await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 30, note: "usage limit resets" });
    expect(set.ok).toBe(true);
    expect(task(rig).wake).toMatchObject({ dueAt: clock + 30 * 60_000, note: "usage limit resets" });
    const again = await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 60, note: "later" });
    expect(again.ok && (again.result as { replaced: boolean }).replaced).toBe(true);
    expect(task(rig).wake!.note).toBe("later");
    const cleared = await rig.call(id, "wake_me", { op: "clear", taskId });
    expect(cleared.ok && (cleared.result as { cleared: boolean }).cleared).toBe(true);
    expect(task(rig).wake).toBeUndefined();
    const kinds = task(rig).history.map((h) => h.kind);
    expect(kinds.filter((k) => k === "wake_set").length).toBe(2);
    expect(kinds).toContain("wake_cleared");
  });

  test("clearing nothing writes no history", async () => {
    const { id, taskId } = await workingRig();
    const before = task(rig).history.length;
    await rig.call(id, "wake_me", { op: "clear", taskId });
    expect(task(rig).history.length).toBe(before);
  });

  test("refuses a note with control characters, an unknown task and a to-do item", async () => {
    const { id, taskId } = await workingRig();
    const bad = await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 10, note: "a\u202eb" });
    expect(bad.ok === false && bad.error.code).toBe("INVALID_ARGUMENT");
    const none = await rig.call(id, "wake_me", { op: "set", taskId: "nope", afterMinutes: 10, note: "x" });
    expect(none.ok).toBe(false);
    await ctxOf(rig).mutate((d) => { d.tasks[0].state = "draft"; });
    const draft = await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 10, note: "x" });
    expect(draft.ok === false && draft.error.code).toBe("TASK_NOT_ACTIVE");
    expect(draft.ok === false && draft.error.message).toBe(
      "This task has not started. A wake is kept only for a queued, working or paused task.",
    );
    expect(task(rig).wake).toBeUndefined();
  });

  test("a paused or queued task takes a wake, and the pause keeps it", async () => {
    const { id, taskId } = await workingRig();
    await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 10, note: "until CI passes" });
    await rig.svc.request({ kind: "pause_task", taskId } as never, LOCAL);
    expect(task(rig).wake?.note).toBe("until CI passes");
    const replaced = await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 10, note: "still paused" });
    expect(replaced.ok).toBe(true);
    await ctxOf(rig).mutate((d) => { d.tasks[0].state = "queued"; });
    expect((await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 10, note: "queued" })).ok).toBe(true);
    clock += 10 * 60_000;
    await fireDueWakes(ctxOf(rig));
    expect(task(rig).wake).toBeUndefined();
  });

  test("only the lead can set one", async () => {
    const { taskId } = await workingRig();
    await expect(wakeMe(ctxOf(rig), "user", { op: "set", taskId, afterMinutes: 10, note: "x" })).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
    expect(task(rig).wake).toBeUndefined();
  });

  test("a cancelled task is finished, and a held task may still set one", async () => {
    const { id, taskId } = await workingRig();
    await ctxOf(rig).mutate((d) => { d.tasks[0].hold = { kind: "lead_stopped", since: clock }; });
    const held = await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 10, note: "after the hold" });
    expect(held.ok).toBe(true);
    expect(task(rig).wake).toBeDefined();
    await ctxOf(rig).mutate((d) => { delete d.tasks[0].hold; });
    await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
    expect(task(rig).wake).toBeUndefined();
    const done = await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 10, note: "x" });
    expect(done.ok === false && ["TASK_FINISHED", "UNKNOWN_TASK"].includes(done.error.code)).toBe(true);
  });
});

describe("a due wake", () => {
  test("tells the lead once and records that it fired", async () => {
    const { id, taskId } = await workingRig();
    await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 5, note: "check the limit" });
    await fireDueWakes(ctxOf(rig));
    expect(task(rig).wake).toBeDefined();
    clock += 5 * 60_000;
    await fireDueWakes(ctxOf(rig));
    await fireDueWakes(ctxOf(rig));
    expect(task(rig).wake).toBeUndefined();
    expect(task(rig).history.filter((h) => h.kind === "wake_fired").length).toBe(1);
    await until(() => leadLines(rig).includes("check the limit"), "the wake line");
    expect(leadLines(rig).split("check the limit").length - 1).toBe(1);
  });

  test("a task that finishes or is cancelled loses its wake", async () => {
    const { id, taskId } = await workingRig();
    await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 5, note: "x" });
    await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
    expect(task(rig).wake).toBeUndefined();
    expect(task(rig).history.some((h) => h.kind === "wake_cleared")).toBe(true);
  });

  test("comes due on the service's own timer, with no tick needed", async () => {
    const { id, taskId } = await workingRig();
    await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 5, note: "timer" });
    clock += 5 * 60_000;
    // Any committed write re-arms the timer against the clock as it now reads.
    await ctxOf(rig).mutate(() => {});
    await until(() => task(rig).history.some((h) => h.kind === "wake_fired"), "the wake to fire");
    await until(() => leadLines(rig).includes("timer"), "the wake line");
  });

  test("an overdue wake fires after the service loads again", async () => {
    const { id, taskId } = await workingRig();
    await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 5, note: "overdue" });
    stopEverything(rig);
    clock += 10 * 60_000;
    const again = restartedService(rig, { now: () => clock }, extras);
    await again.svc.start();
    await until(() => again.svc.state().tasks[0]!.history.some((h) => h.kind === "wake_fired"), "the overdue wake");
    expect(again.svc.state().tasks[0]!.wake).toBeUndefined();
    await until(() => again.injected.some((l) => l.text.includes("overdue")), "the wake line");
  });

  test("stopping every task pauses them and keeps the wake", async () => {
    const { id, taskId } = await workingRig();
    await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 5, note: "x" });
    await rig.svc.request({ kind: "stop_all" } as never, LOCAL);
    expect(task(rig).wake?.note).toBe("x");
  });

  test("closing the Lead drops the wake", async () => {
    const { id, taskId } = await workingRig();
    await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 5, note: "x" });
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    expect(rig.svc.state().tasks.every((t) => t.wake === undefined)).toBe(true);
  });
});
