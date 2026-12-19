import { afterEach, expect, test } from "bun:test";
import type { LeadCtx } from "../../src/lead/service";
import { LEAD_EVENT } from "../../src/lead/templates";
import { makeRig, openLeadRow, restartedService, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = (r: Rig) => (r.svc as unknown as { ctx: LeadCtx }).ctx;
const endTurn = (leadId: string) => rig.svc.onLeadTurnEnding(leadId, { stopReason: "end_turn", at: Date.now() } as never);

/** Lines stay queued until the session opens a turn for them, as with an agent that announces its turns. */
function confirmingRig(): Rig {
  const r: Rig = makeRig({ inject: (line) => (r.injected.push(line), "awaiting-turn" as never) });
  return r;
}

test("a turn that ends with the re-plan line still queued leaves the window open until the Lead is handed it", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const taskId = "t-finished";
  // Mid-turn: nothing reaches the Lead until its turn ends.
  rig.deliverable = new Set();
  await ctxOf(rig).mutate((d) => {
    d.todos.replanPending = { taskId, since: Date.now() };
  });
  ctxOf(rig).outbox.queue({ id: "done", sessionId: id, kind: "lead-event", text: LEAD_EVENT.task_done({ t: "Finished", todos: 1, hold: 1 }), taskIds: [taskId] } as never);
  endTurn(id);
  await new Promise((r) => setTimeout(r, 60));
  expect(rig.svc.state().todos.replanPending?.taskId).toBe(taskId);

  rig.deliverable = "all";
  rig.svc.drainOutbox();
  expect(rig.injected.some((l) => l.id === "done")).toBe(true);
  endTurn(id);
  await until(() => rig.svc.state().todos.replanPending === undefined, "the window to close");
});

test("a turn opened by the line asking for the re-plan closes the window", async () => {
  rig = confirmingRig();
  const id = await openLeadRow(rig);
  const taskId = "t-finished";
  await ctxOf(rig).mutate((d) => {
    d.todos.replanPending = { taskId, since: Date.now() };
  });
  ctxOf(rig).outbox.queue({ id: "done", sessionId: id, kind: "lead-event", text: LEAD_EVENT.task_done({ t: "Finished", todos: 1, hold: 1 }), taskIds: [taskId] } as never);
  rig.svc.deliveryEdges([], [id]);
  expect(ctxOf(rig).leadTurn?.line?.id).toBe("done");
  endTurn(id);
  await until(() => rig.svc.state().todos.replanPending === undefined, "the window to close");
});

test("the hold never ends by time: an old marker stays until the Lead's turn that was handed the line ends", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const taskId = "t-finished";
  await ctxOf(rig).mutate((d) => {
    d.todos.replanPending = { taskId, since: Date.now() - 30 * 86_400_000 };
  });
  await new Promise((r) => setTimeout(r, 60));
  expect(rig.svc.state().todos.replanPending?.taskId).toBe(taskId);
  expect(id).toBeDefined();
});

test("a Lead that is paused is not waited for", async () => {
  rig = makeRig();
  await openLeadRow(rig);
  await ctxOf(rig).mutate((d) => {
    d.todos.replanPending = { taskId: "t-finished", since: Date.now() };
  });
  await rig.svc.request({ kind: "pause_lead" } as never, { local: true } as never);
  await until(() => rig.svc.state().todos.replanPending === undefined, "the hold to drop on pause");
});

test("a Lead that goes unavailable is not waited for", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  await ctxOf(rig).mutate((d) => {
    d.todos.replanPending = { taskId: "t-finished", since: Date.now() };
  });
  rig.svc.onLeadTurnEnding(id, { stopReason: "error", error: { category: "rate_limited", message: "limit", retryable: false, retryAfterMs: 3_600_000 }, at: Date.now() } as never);
  await until(() => rig.svc.state().lead?.unavailable !== undefined, "the Lead to go down");
  await until(() => rig.svc.state().todos.replanPending === undefined, "the hold to drop");
});

test("a stopped turn that was handed the line ends the hold too", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  await ctxOf(rig).mutate((d) => {
    d.todos.replanPending = { taskId: "t-finished", since: Date.now() };
  });
  rig.svc.onLeadTurnEnding(id, { stopReason: "cancelled", at: Date.now() } as never);
  await until(() => rig.svc.state().todos.replanPending === undefined, "the hold to drop after a stop");
});

test("a failed turn that changed something and will not be retried ends the hold", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  await ctxOf(rig).mutate((d) => {
    d.todos.replanPending = { taskId: "t-finished", since: Date.now() };
  });
  rig.svc.onLeadTurnEnding(id, { stopReason: "error", error: { category: "server_error", message: "boom", retryable: true }, at: Date.now() } as never);
  await until(() => rig.svc.state().todos.replanPending === undefined, "the hold to drop after a failure");
});

test("a hold left by a restart with no line to wait for is released at start", async () => {
  rig = makeRig();
  await openLeadRow(rig);
  await ctxOf(rig).mutate((d) => {
    d.todos.replanPending = { taskId: "t-finished", since: Date.now() };
  });
  for (const row of rig.rows.values()) row.running = false;
  const again = restartedService(rig);
  try {
    expect(again.svc.state().todos.replanPending?.taskId).toBe("t-finished");
    await again.svc.start();
    expect(again.svc.state().todos.replanPending).toBeUndefined();
  } finally {
    await again.svc.sweeping;
    again.svc.dispose();
  }
});
