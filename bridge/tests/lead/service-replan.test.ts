import { afterEach, expect, test } from "bun:test";
import type { LeadCtx } from "../../src/lead/service";
import { TASK_DONE_REPLAN_TAIL } from "../../src/lead/templates";
import { makeRig, openLeadRow, until, type Rig } from "./support";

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
    d.backlog.replanPending = { taskId, since: Date.now() };
  });
  ctxOf(rig).outbox.queue({ id: "done", sessionId: id, kind: "lead-event", text: `A task finished.${TASK_DONE_REPLAN_TAIL}`, taskIds: [taskId] } as never);
  endTurn(id);
  await new Promise((r) => setTimeout(r, 60));
  expect(rig.svc.state().backlog.replanPending?.taskId).toBe(taskId);

  rig.deliverable = "all";
  rig.svc.drainOutbox();
  expect(rig.injected.some((l) => l.id === "done")).toBe(true);
  endTurn(id);
  await until(() => rig.svc.state().backlog.replanPending === undefined, "the window to close");
});

test("a turn opened by the line asking for the re-plan closes the window", async () => {
  rig = confirmingRig();
  const id = await openLeadRow(rig);
  const taskId = "t-finished";
  await ctxOf(rig).mutate((d) => {
    d.backlog.replanPending = { taskId, since: Date.now() };
  });
  ctxOf(rig).outbox.queue({ id: "done", sessionId: id, kind: "lead-event", text: `A task finished.${TASK_DONE_REPLAN_TAIL}`, taskIds: [taskId] } as never);
  rig.svc.deliveryEdges([], [id]);
  expect(ctxOf(rig).leadTurn?.line?.id).toBe("done");
  endTurn(id);
  await until(() => rig.svc.state().backlog.replanPending === undefined, "the window to close");
});
