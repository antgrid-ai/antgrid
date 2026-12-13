import { afterEach, describe, expect, test } from "bun:test";
import { closeLead, closeTask as closeTaskCommand, pauseLead, restartLead, resumeLead, stopAll } from "../../src/lead/commands/workers";
import { resetStore, startTask } from "../../src/lead/commands/tasks";
import { git, LOCAL, makeRepo, makeRig, openLeadRow, REMOTE, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

async function draftTask(leadId: string) {
  const said = await rig.svc.request({ kind: "say", text: "please fix the login bug" } as never, LOCAL);
  const msgId = String(said.messageId);
  const r = await rig.call(leadId, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" } }],
    allowedCommands: [], plan: [{ goal: 0, text: "Fix it" }],
  });
  return { r, msgId };
}

describe("lead service", () => {
  test("a call without the lead's secret is refused", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const r = await rig.svc.tool({ terminalId: id, secret: "nope" }, "get_state", {});
    expect(r.ok).toBe(false);
    if (!r.ok) expect(r.error.code).toBe("NOT_THE_LEAD");
  });

  test("an unknown tool and bad arguments are invalid", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const a = await rig.call(id, "nope", {});
    const b = await rig.call(id, "bind_message", { extra: 1 });
    expect(a.ok === false && a.error.code).toBe("INVALID_ARGUMENT");
    expect(b.ok === false && b.error.code).toBe("INVALID_ARGUMENT");
  });

  test("the lead cannot do what only the user may", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { r } = await draftTask(id);
    expect(r.ok).toBe(true);
    const state = rig.svc.state();
    expect(state.tasks).toHaveLength(1);
    expect(state.tasks[0]!.state).toBe("draft");
  });

  test("every action only the user may take refuses the lead as the actor", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await draftTask(id);
    const taskId = rig.svc.state().tasks[0]!.id;
    const ctx = (rig.svc as unknown as { ctx: Parameters<typeof closeLead>[0] }).ctx;
    const attempts: Array<[string, () => Promise<unknown>]> = [
      ["close_lead", () => closeLead(ctx, "lead")],
      ["pause_lead", () => pauseLead(ctx, "lead")],
      ["resume_lead", () => resumeLead(ctx, "lead")],
      ["stop_all", () => stopAll(ctx, "lead")],
      ["restart_lead", () => restartLead(ctx, "lead")],
      ["start_task", () => startTask(ctx, "lead", { taskId })],
      ["close_task", () => closeTaskCommand(ctx, "lead", { taskId })],
      ["reset_store", () => resetStore(ctx, "lead")],
    ];
    for (const [name, run] of attempts) {
      await expect(run(), name).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
    }
    expect(rig.svc.state().tasks[0]!.state).toBe("draft");
    expect(rig.svc.state().lead!.status).toBe("running");
  });

  test("start_task stores integration.base from development, else the current branch", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await draftTask(id);
    const taskId = rig.svc.state().tasks[0]!.id;
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    expect(rig.svc.state().tasks[0]!.integration?.base).toBe("development");
    expect(rig.svc.state().tasks[0]!.state).toBe("working");
    rig.cleanup();

    const repo = makeRepo("main");
    rig = makeRig({ repo });
    const id2 = await openLeadRow(rig);
    await draftTask(id2);
    await rig.svc.request({ kind: "start_task", taskId: rig.svc.state().tasks[0]!.id } as never, LOCAL);
    expect(rig.svc.state().tasks[0]!.integration?.base).toBe("main");
  });

  test("a phone cannot step in", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await expect(rig.svc.request({ kind: "step_in", sessionId: "x" } as never, REMOTE)).rejects.toMatchObject({ code: "LEAD_ROW_LOCKED" });
    void id;
  });

  test("run_proof and integrate refuse", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const a = await rig.call(id, "run_proof", { goalId: "g1" });
    expect(a.ok === false && a.error.code).toBe("INTERNAL");
    const b = await rig.call(id, "integrate", { taskId: "t1", workerId: "w1" });
    expect(b.ok === false && b.error.code).toBe("INTERNAL");
  });

  test("start_worker makes a worker in its own copy and sends the instruction", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await draftTask(id);
    const taskId = rig.svc.state().tasks[0]!.id;
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const goalId = rig.svc.state().tasks[0]!.goals[0]!.id;
    const r = await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
    expect(r.ok).toBe(true);
    const w = rig.svc.state().workers[0]!;
    expect(w.branch).toMatch(/\//);
    expect(git(rig.repo, "branch", "--list", w.branch!)).toContain(w.branch!);
    expect(rig.injected.some((l) => l.sessionId === w.sessionId)).toBe(true);
    expect(rig.svc.state().tasks[0]!.busy).toBeUndefined();
  });

  test("keepsWarm follows working tasks", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    expect(rig.svc.keepsWarm()).toBe(false);
    await draftTask(id);
    await rig.svc.request({ kind: "start_task", taskId: rig.svc.state().tasks[0]!.id } as never, LOCAL);
    expect(rig.svc.keepsWarm()).toBe(true);
  });
});
