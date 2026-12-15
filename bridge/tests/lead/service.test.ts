import { afterEach, describe, expect, spyOn, test } from "bun:test";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { agentRuntime } from "../../src/agent-runtime";
import { LeadStoreStateSchema, type LeadNotice } from "../../src/lead/contracts";
import { closeLead, closeTask as closeTaskCommand, pauseLead, restartLead, resumeLead, stopAll } from "../../src/lead/commands/workers";
import { raiseNeedsYou, resetStore, startTask } from "../../src/lead/commands/tasks";
import { LEAD_USER_PREFIX_RE } from "../../src/lead/templates";
import { emptyLeadState, leadStorePath } from "../../src/lead/store";
import { LeadService } from "../../src/lead/service";
import { bootCore } from "./core-rig";
import {
  draftTask as draft, git, LOCAL, makeRepo, makeRig, openLeadRow, REMOTE, restartedService, stopEverything, until, working,
  type Rig,
} from "./support";

let rig: Rig;
let extras: LeadService[] = [];
afterEach(() => {
  for (const x of extras) x.dispose();
  extras = [];
  rig?.cleanup();
});

const draftTask = async (leadId: string) => draft(rig, leadId);

type Ctx = {
  mutate<T>(fn: (d: any) => T): Promise<T>;
  runaway: { countInWindow(taskId: string): number; recordAutoReply(t: string, w: string, text: string): void };
  outbox: { queue(line: { id: string; sessionId: string; kind: string; text: string }): unknown; lines: { id: string }[] };
};
const ctxOf = (r: Rig): Ctx => (r.svc as unknown as { ctx: Ctx }).ctx;

function commitInWorker(r: Rig, workerId: string): void {
  const cwd = r.svc.state().workers.find((w) => w.sessionId === workerId)!.profile.checkoutPath;
  writeFileSync(join(cwd, "b.txt"), "b\n");
  git(cwd, "add", ".");
  git(cwd, "commit", "-q", "-m", "work");
}

const workerLines = (r: Rig, workerId: string) => r.injected.filter((l) => l.sessionId === workerId);
const leadEvents = (r: Rig) => r.injected.filter((l) => l.kind === "lead-event").map((l) => l.text).join("\n");
const openItem = (r: Rig, kind: string) => r.svc.state().needsYou.find((n) => n.kind === kind && n.resolvedAt === undefined);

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
    const b = await rig.call(id, "get_state", { extra: 1 });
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

describe("lead service: opening", () => {
  test("open writes the store before starting the row", async () => {
    rig = makeRig();
    let onDisk: { lead?: { sessionId: string; status: string } } | undefined;
    rig.onStart = () => {
      onDisk = JSON.parse(readFileSync(leadStorePath(rig.abDir, "p"), "utf8"));
    };
    const r = await rig.svc.request({ kind: "open", tool: "claude-code", concurrency: 2 } as never, LOCAL);
    expect(onDisk?.lead).toMatchObject({ sessionId: String(r.sessionId), status: "running" });
    expect(rig.started).toEqual([String(r.sessionId)]);
  });

  test("open refuses a second lead with LEAD_ALREADY_OPEN", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await expect(rig.svc.request({ kind: "open", tool: "claude-code" } as never, LOCAL)).rejects.toMatchObject({ code: "LEAD_ALREADY_OPEN" });
    expect(rig.svc.state().lead!.sessionId).toBe(id);
    expect(rig.rows.size).toBe(1);
  });

  test("open refuses an unknown tool and an incapable one, creating no row", async () => {
    rig = makeRig({ leadToolStatus: (t) => (t === "mystery" ? "unknown" : t === "plain" ? "not_capable" : "ok") });
    await expect(rig.svc.request({ kind: "open", tool: "mystery" } as never, LOCAL)).rejects.toMatchObject({ code: "LEAD_VENDOR_UNKNOWN" });
    await expect(rig.svc.request({ kind: "open", tool: "plain" } as never, LOCAL)).rejects.toMatchObject({ code: "LEAD_NOT_CAPABLE" });
    expect(rig.rows.size).toBe(0);
    expect(rig.svc.state().lead).toBeNull();
  });

  for (const [status, reason] of [["unknown", "LEAD_VENDOR_UNKNOWN"], ["not_capable", "LEAD_NOT_CAPABLE"]] as const) {
    test(`a stored lead tool that is ${status.replace("_", " ")} raises lead_stopped with ${reason}`, async () => {
      rig = makeRig();
      const { id, taskId } = await working(rig);
      stopEverything(rig);
      const again = restartedService(rig, { leadToolStatus: () => status }, extras);
      await again.svc.start();
      const state = again.svc.state();
      expect(state.lead!.status).toBe("stopped");
      expect(state.lead!.sessionId).toBe(id);
      expect(again.started).not.toContain(id);
      expect(state.needsYou.find((n) => n.kind === "lead_stopped" && n.resolvedAt === undefined)?.detail).toMatchObject({ reason });
      expect(state.tasks.find((t) => t.id === taskId)!.hold?.kind).toBe("lead_stopped");
    });
  }

  test("a tool this computer does not have is refused at open and stops the stored lead at boot", async () => {
    const probe = spyOn(agentRuntime, "discover").mockResolvedValue({ status: "unavailable", reason: "not installed" } as never);
    try {
      const fresh = await bootCore({ env: { ANTGRID_LEAD: "1" } });
      try {
        await expect(
          (fresh.core.lead as unknown as LeadService).request({ kind: "open", tool: "claude-code" } as never, LOCAL),
        ).rejects.toMatchObject({ code: "LEAD_VENDOR_UNKNOWN" });
        expect(probe).toHaveBeenCalled();
      } finally {
        await fresh.cleanup();
      }

      const stored = await bootCore({
        env: { ANTGRID_LEAD: "1" },
        rows: [{ id: "lead-row", role: "lead" }],
        seedFiles: (abDir, projectId) => {
          const state = LeadStoreStateSchema.parse({
            ...emptyLeadState(projectId),
            lead: { sessionId: "lead-row", tool: "claude-code", concurrency: 2, status: "running", openedAt: 1 },
          });
          writeFileSync(leadStorePath(abDir, projectId), JSON.stringify(state));
        },
      });
      try {
        const lead = stored.core.lead!;
        await lead.start();
        expect(lead.state().lead!.status).toBe("stopped");
        expect(lead.state().needsYou.find((n) => n.kind === "lead_stopped")?.detail).toMatchObject({ reason: "LEAD_VENDOR_UNKNOWN" });
      } finally {
        await stored.cleanup();
      }
    } finally {
      probe.mockRestore();
    }
  });
});

describe("lead service: user messages and slots", () => {
  test("say records a chat UserMessage and queues one lead-user line with the prefix", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const r = await rig.svc.request({ kind: "say", text: "hello lead" } as never, LOCAL);
    const m = rig.svc.state().userMessages.find((x) => x.id === r.messageId)!;
    expect(m).toMatchObject({ text: "hello lead", via: "chat", taskId: null });
    const lines = rig.injected.filter((l) => l.kind === "lead-user");
    expect(lines).toHaveLength(1);
    expect(lines[0]!.sessionId).toBe(id);
    expect(lines[0]!.text).toMatch(LEAD_USER_PREFIX_RE);
    expect(lines[0]!.text.endsWith("hello lead")).toBe(true);
  });

  test("start_task moves a draft to working when a slot is free", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(id);
    const r = await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    expect(r.state).toBe("working");
    expect(rig.svc.state().tasks[0]!.startedAt).toBeDefined();
    expect(leadEvents(rig)).toContain("started");
  });

  test("a fourth task waits as queued at concurrency 3, with the bridge's reason as its now line", async () => {
    rig = makeRig();
    const r = await rig.svc.request({ kind: "open", tool: "claude-code", concurrency: 3 } as never, LOCAL);
    const id = String(r.sessionId);
    rig.svc.mintToolSecret(id, "run1");
    const ids: string[] = [];
    for (let n = 1; n <= 4; n++) ids.push((await draft(rig, id, n)).taskId);
    for (const taskId of ids) await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const tasks = ids.map((t) => rig.svc.state().tasks.find((x) => x.id === t)!);
    expect(tasks.map((t) => t.state)).toEqual(["working", "working", "working", "queued"]);
    expect(tasks[3]!.now).toMatchObject({ by: "bridge", text: "Queued · Starts when a slot frees up" });
    expect(leadEvents(rig)).toContain('Task "Fix bug 4" is queued: Queued · Starts when a slot frees up.');

    // A finished task frees the slot and the queued one starts on its own.
    await rig.svc.request({ kind: "cancel_task", taskId: ids[0], confirmed: true } as never, LOCAL);
    const after = rig.svc.state().tasks.find((x) => x.id === ids[3])!;
    expect(after.state).toBe("working");
    expect(after.now).toBeUndefined();
  });
});

describe("lead service: cancel and close", () => {
  test("cancel_task unconfirmed with unmerged commits returns needsConfirm with the branches", async () => {
    rig = makeRig();
    const { taskId, workerId } = await working(rig);
    commitInWorker(rig, workerId);
    const branch = rig.svc.state().workers[0]!.branch!;
    const r = await rig.svc.request({ kind: "cancel_task", taskId, confirmed: false } as never, LOCAL);
    expect(r).toMatchObject({ needsConfirm: true, commits: 1, branches: [branch] });
    expect(rig.svc.state().tasks[0]!.state).toBe("working");

    await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
    expect(rig.svc.state().tasks[0]!.state).toBe("cancelled");
    expect(rig.stopped).toContain(workerId);
  });

  test("cancel_task unconfirmed with nothing unmerged cancels at once", async () => {
    rig = makeRig();
    const { taskId } = await working(rig);
    const r = await rig.svc.request({ kind: "cancel_task", taskId, confirmed: false } as never, LOCAL);
    expect(r).toEqual({ cancelled: true });
  });

  test("a lead cancel returns NEEDS_CONFIRM and raises cancel_confirm", async () => {
    rig = makeRig();
    const { id, taskId, workerId } = await working(rig);
    commitInWorker(rig, workerId);
    const r = await rig.call(id, "change_task", { taskId, op: "cancel" });
    expect(r.ok).toBe(false);
    if (r.ok) return;
    expect(r.error.code).toBe("NEEDS_CONFIRM");
    expect(r.error.detail).toMatchObject({ commits: 1 });
    const item = openItem(rig, "cancel_confirm")!;
    expect(item).toMatchObject({ taskId });
    expect(item.detail).toMatchObject({ commits: 1 });
    expect(rig.svc.state().tasks[0]!.state).toBe("working");

    // Asking again does not stack a second question.
    await rig.call(id, "change_task", { taskId, op: "cancel" });
    expect(rig.svc.state().needsYou.filter((n) => n.kind === "cancel_confirm")).toHaveLength(1);

    await rig.svc.request({ kind: "answer_needs_you", needsYouId: item.id, choice: "keep_working" } as never, LOCAL);
    expect(rig.svc.state().tasks[0]!.state).toBe("working");
    expect(openItem(rig, "cancel_confirm")).toBeUndefined();
  });

  test("confirming a lead cancel cancels the task", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    await rig.call(id, "change_task", { taskId, op: "cancel" });
    const item = openItem(rig, "cancel_confirm")!;
    await rig.svc.request({ kind: "answer_needs_you", needsYouId: item.id, choice: "cancel_task" } as never, LOCAL);
    expect(rig.svc.state().tasks[0]!.state).toBe("cancelled");
    expect(openItem(rig, "cancel_confirm")).toBeUndefined();
  });

  test("close pauses non-finished tasks and the closed notice lists branches with unmerged work", async () => {
    rig = makeRig();
    const { workerId, taskId } = await working(rig);
    commitInWorker(rig, workerId);
    const branch = rig.svc.state().workers[0]!.branch!;
    const notices: LeadNotice[] = [];
    rig.svc.onNotice((n) => notices.push(n));
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    const state = rig.svc.state();
    expect(state.lead!.status).toBe("closed");
    expect(state.tasks[0]!.state).toBe("paused");
    expect(state.workers[0]!.wantRunning).toBe(false);
    expect(rig.stopped).toContain(workerId);
    expect(notices).toEqual([{ kind: "closed", kept: [{ taskId, title: "Fix bug 1", branches: [branch] }] }]);
  });

  test("close leaves a finished task alone and lists nothing without unmerged work", async () => {
    rig = makeRig();
    const { taskId } = await working(rig);
    await rig.svc.request({ kind: "cancel_task", taskId, confirmed: true } as never, LOCAL);
    const notices: LeadNotice[] = [];
    rig.svc.onNotice((n) => notices.push(n));
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    expect(rig.svc.state().tasks[0]!.state).toBe("cancelled");
    expect(notices).toEqual([{ kind: "closed", kept: [] }]);
  });
});

describe("lead service: the user takes control and gives it back", () => {
  test("return_to_lead delivers the held lines in order and tells the lead", async () => {
    rig = makeRig();
    const { id, workerId } = await working(rig);
    // The worker is mid-turn, so what the Lead sends waits.
    rig.deliverable = new Set([id]);
    const before = workerLines(rig, workerId).length;
    await rig.call(id, "send_to_worker", { workerId, text: "first step" });
    await rig.call(id, "send_to_worker", { workerId, text: "second step" });
    expect(workerLines(rig, workerId)).toHaveLength(before);

    await rig.svc.request({ kind: "step_in", sessionId: workerId } as never, LOCAL);
    expect(rig.svc.state().workers[0]!.inControl).toBeDefined();
    const refused = await rig.call(id, "send_to_worker", { workerId, text: "third step" });
    expect(refused.ok === false && refused.error.code).toBe("WORKER_BUSY_USER");

    rig.deliverable = "all";
    await rig.svc.request({ kind: "return_to_lead", sessionId: workerId } as never, LOCAL);
    expect(rig.svc.state().workers[0]!.inControl).toBeUndefined();
    expect(workerLines(rig, workerId).map((l) => l.text).join("\n")).toContain("first step");
    // One line per boundary; the next goes in on the edge the first one opens.
    rig.svc.deliveryEdges([workerId], []);
    const delivered = workerLines(rig, workerId).slice(before).map((l) => l.text);
    expect(delivered).toHaveLength(2);
    expect(delivered[0]).toContain("first step");
    expect(delivered[1]).toContain("second step");
    expect(leadEvents(rig)).toContain("returned control of the agent");
    expect(leadEvents(rig)).toContain(`Call read_agent_history with worker ${workerId}`);
    expect(rig.svc.state().tasks[0]!.history.some((h) => h.kind === "user_returned")).toBe(true);
  });

  test("return_to_lead without being in control is refused", async () => {
    rig = makeRig();
    const { workerId } = await working(rig);
    await expect(rig.svc.request({ kind: "return_to_lead", sessionId: workerId } as never, LOCAL)).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
  });

  test("a phone can hand back an agent the computer took", async () => {
    rig = makeRig();
    const { workerId } = await working(rig);
    await rig.svc.request({ kind: "step_in", sessionId: workerId } as never, LOCAL);
    expect(rig.svc.state().workers[0]!.inControl?.via).toBe("step_in");
    await rig.svc.request({ kind: "return_to_lead", sessionId: workerId } as never, REMOTE);
    expect(rig.svc.state().workers[0]!.inControl).toBeUndefined();
    expect(rig.svc.state().tasks[0]!.history.some((h) => h.kind === "user_returned")).toBe(true);
    expect(leadEvents(rig)).toContain("returned control of the agent");
    await expect(rig.svc.request({ kind: "return_to_lead", sessionId: workerId } as never, REMOTE)).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
  });

  test("typing to an agent takes control once and tells the lead each time", async () => {
    rig = makeRig();
    const { id, workerId } = await working(rig);
    const state = () => rig.svc.state();
    rig.svc.onUserPromptToWorker(workerId, "a");
    await until(() => state().workers[0]!.inControl !== undefined, "typed control");
    expect(state().workers[0]!.inControl?.via).toBe("typed");
    expect(state().tasks[0]!.history.some((h) => h.text === "The user typed to an agent and took control of it.")).toBe(true);
    rig.svc.onUserPromptToWorker(workerId, "b");
    await new Promise((r) => setTimeout(r, 30));
    const told = rig.injected.filter((l) => l.kind === "lead-report" && l.text.includes("wrote to agent"));
    expect(told.length).toBe(2);
    expect(told.filter((l) => l.text.includes("The user now has control")).length).toBe(1);
    const refused = await rig.call(id, "send_to_worker", { workerId, text: "hello" });
    expect(refused.ok === false && refused.error.code).toBe("WORKER_BUSY_USER");
    await rig.svc.request({ kind: "return_to_lead", sessionId: workerId } as never, REMOTE);
    expect(state().workers[0]!.inControl).toBeUndefined();
  });

  test("lines for a worker wait while the task is held, the user is in control, or the lead is not running", async () => {
    rig = makeRig();
    const { workerId, taskId } = await working(rig);
    const ctx = ctxOf(rig);
    let n = 0;
    const attempt = (text: string) => {
      n += 1;
      ctx.outbox.queue({ id: `line-${n}`, sessionId: workerId, kind: "lead-instruction", text });
    };
    const delivered = () => workerLines(rig, workerId).map((l) => l.text);
    const release = async () => {
      rig.svc.deliveryEdges([workerId], []);
      await Promise.resolve();
    };

    // Held task.
    await ctx.mutate((d) => { d.tasks.find((t: any) => t.id === taskId).hold = { kind: "stuck", since: 1 }; });
    attempt("while held");
    expect(delivered().some((t) => t.includes("while held"))).toBe(false);
    await ctx.mutate((d) => { delete d.tasks.find((t: any) => t.id === taskId).hold; });
    await release();
    expect(delivered().some((t) => t.includes("while held"))).toBe(true);

    // User in control.
    await rig.svc.request({ kind: "step_in", sessionId: workerId } as never, LOCAL);
    attempt("while stepped in");
    expect(delivered().some((t) => t.includes("while stepped in"))).toBe(false);
    await rig.svc.request({ kind: "return_to_lead", sessionId: workerId } as never, LOCAL);
    expect(delivered().some((t) => t.includes("while stepped in"))).toBe(true);

    // Lead paused.
    await rig.svc.request({ kind: "pause_lead" } as never, LOCAL);
    attempt("while paused");
    expect(delivered().some((t) => t.includes("while paused"))).toBe(false);
    await rig.svc.request({ kind: "resume_lead" } as never, LOCAL);
    expect(delivered().some((t) => t.includes("while paused"))).toBe(true);

    // Lead stopped.
    rig.svc.onLeadExited({ exitCode: 1 });
    await until(() => rig.svc.state().lead!.status === "stopped", "the lead to be marked stopped");
    attempt("while stopped");
    expect(delivered().some((t) => t.includes("while stopped"))).toBe(false);
  });
});

describe("lead service: the lead stopping", () => {
  test("a lead stop raises lead_stopped and holds the tasks", async () => {
    rig = makeRig();
    const { taskId } = await working(rig);
    rig.svc.onLeadExited({ exitCode: 3 });
    await until(() => rig.svc.state().lead!.status === "stopped", "the lead to be marked stopped");
    const state = rig.svc.state();
    expect(state.tasks.find((t) => t.id === taskId)!.hold?.kind).toBe("lead_stopped");
    expect(openItem(rig, "lead_stopped")?.detail).toMatchObject({ exitCode: 3 });
    // A second exit report adds no second question.
    rig.svc.onLeadExited({ exitCode: 3 });
    await new Promise((r) => setTimeout(r, 30));
    expect(rig.svc.state().needsYou.filter((n) => n.kind === "lead_stopped")).toHaveLength(1);
  });

  test("a stop the bridge asked for is not a lead stop", async () => {
    rig = makeRig();
    await working(rig);
    await rig.svc.request({ kind: "close" } as never, LOCAL);
    rig.svc.onLeadExited({ exitCode: 0 });
    await new Promise((r) => setTimeout(r, 30));
    expect(rig.svc.state().needsYou).toEqual([]);
  });

  test("restart_lead clears the holds and the old secret stops working", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const oldSecret = rig.svc.toolSecret(id)!.secret;
    rig.svc.onLeadExited({ exitCode: 1 });
    await until(() => rig.svc.state().lead!.status === "stopped", "the lead to be marked stopped");
    rig.started.length = 0;
    await rig.svc.request({ kind: "restart_lead" } as never, LOCAL);
    const state = rig.svc.state();
    expect(state.lead!.status).toBe("running");
    expect(state.tasks.find((t) => t.id === taskId)!.hold).toBeUndefined();
    expect(openItem(rig, "lead_stopped")).toBeUndefined();
    expect(rig.started).toContain(id);

    // The new run gets its own secret, as the spawn does.
    const fresh = rig.svc.mintToolSecret(id, "run2");
    expect(fresh).not.toBe(oldSecret);
    const stale = await rig.svc.tool({ terminalId: id, secret: oldSecret }, "get_state", {});
    expect(stale.ok === false && stale.error.code).toBe("NOT_THE_LEAD");
    expect((await rig.svc.tool({ terminalId: id, secret: fresh }, "get_state", {})).ok).toBe(true);
  });
});

describe("lead service: workers", () => {
  test("a worker turn-end queues a lead-report and feeds the stall tracker", async () => {
    rig = makeRig();
    const { workerId } = await working(rig);
    rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "I changed the thing.", at: Date.now() });
    await until(() => rig.injected.some((l) => l.kind === "lead-report"), "the report");
    const report = rig.injected.find((l) => l.kind === "lead-report")!;
    expect(report.text).toContain("I changed the thing.");
    await until(() => rig.svc.state().tasks[0]!.stall.recentProgressKeys.length === 1, "the first key");
    expect(rig.svc.state().tasks[0]!.stall.noProgressTurnEnds).toBe(0);

    // Nothing in the copy changed, so the same key counts against the worker.
    rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "Still looking.", at: Date.now() });
    await until(() => rig.svc.state().tasks[0]!.stall.noProgressTurnEnds === 1, "the stall count");
    expect(rig.svc.state().workers[0]!.lastReportAt).toBeDefined();
    expect(rig.injected.filter((l) => l.kind === "lead-report").length).toBe(2);
  });

  test("a turn in which the agent asked the user a question does not count as no progress", async () => {
    rig = makeRig();
    const { workerId } = await working(rig);
    const stall = () => rig.svc.state().tasks[0]!.stall;
    rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "First.", at: Date.now() });
    await until(() => stall().recentProgressKeys.length === 1, "the first key");
    await new Promise((r) => setTimeout(r, 5));

    rig.svc.onWorkerQuestion(workerId, { questionId: "q1", kind: "text", prompt: "Which database?" });
    await until(() => openItem(rig, "worker_question") !== undefined, "the question");
    await new Promise((r) => setTimeout(r, 5));
    const second = Date.now();
    rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "Waiting for an answer.", at: second });
    await until(() => rig.svc.state().workers[0]!.lastReportAt === second, "the second turn");
    expect(stall().noProgressTurnEnds).toBe(0);

    // The question belongs to the turn it was asked in; the next idle turn counts again.
    await new Promise((r) => setTimeout(r, 5));
    rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "Still waiting.", at: Date.now() });
    await until(() => stall().noProgressTurnEnds === 1, "the stall count");
  });

  test("a hand_to_fresh choice makes a new row in the old copy with the preamble", async () => {
    rig = makeRig();
    const { workerId, taskId } = await working(rig);
    const old = rig.svc.state().workers[0]!;
    rig.svc.onWorkerExited(workerId, { exitCode: 2 });
    await until(() => openItem(rig, "worker_exited") !== undefined, "the exit to be raised");
    const item = openItem(rig, "worker_exited")!;
    const r = await rig.svc.request({ kind: "answer_needs_you", needsYouId: item.id, choice: "hand_to_fresh" } as never, LOCAL);
    const freshId = String(r.workerId);
    const state = rig.svc.state();
    const fresh = state.workers.find((w) => w.sessionId === freshId)!;
    expect(fresh).toMatchObject({ taskId, branch: old.branch, wantRunning: true });
    expect(fresh.profile.checkoutPath).toBe(old.profile.checkoutPath);
    expect(rig.rows.get(freshId)!.checkoutId).toBe(rig.rows.get(workerId)!.checkoutId);
    expect(state.workers.find((w) => w.sessionId === workerId)!.wantRunning).toBe(false);
    expect(rig.started).toContain(freshId);
    expect(workerLines(rig, freshId)[0]!.text).toContain(old.profile.checkoutPath);
    expect(openItem(rig, "worker_exited")).toBeUndefined();
    expect(state.tasks[0]!.history.some((h) => h.kind === "worker_replaced")).toBe(true);
    expect(rig.removed).toEqual([]);
  });

  test("activity updates never fire onChange and are kept per worker", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const firstTask = (await draft(rig, id, 1)).taskId;
    const secondTask = (await draft(rig, id, 2)).taskId;
    const workers: string[] = [];
    for (const taskId of [firstTask, secondTask]) {
      await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
      const goalId = rig.svc.state().tasks.find((t) => t.id === taskId)!.goals[0]!.id;
      await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: `W${workers.length}`, instruction: "Go." });
      workers.push(rig.svc.state().workers.find((w) => w.taskId === taskId)!.sessionId);
    }
    const activityOf = (taskId: string) => rig.svc.state().tasks.find((t) => t.id === taskId)!.lastActivityAt;
    let changes = 0;
    rig.svc.onChange(() => { changes += 1; });
    const T = 10_000_000_000_000;
    rig.svc.onWorkerItem(workers[0]!, T);
    await until(() => activityOf(firstTask) === T, "the first worker's activity");
    // Inside the first worker's window, a different worker still gets recorded.
    rig.svc.onWorkerItem(workers[1]!, T + 5);
    await until(() => activityOf(secondTask) === T + 5, "the second worker's activity");
    // The same worker inside its own window is not written again.
    rig.svc.onWorkerItem(workers[0]!, T + 10);
    await new Promise((r) => setTimeout(r, 40));
    expect(activityOf(firstTask)).toBe(T);
    expect(changes).toBe(0);
  });
});

describe("lead service: answering what needs the user", () => {
  async function stuck() {
    rig = makeRig();
    const w = await working(rig);
    await ctxOf(rig).mutate((d) => {
      const t = d.tasks[0];
      t.hold = { kind: "stuck", since: 1 };
      t.stall = { ...t.stall, stalls: 2, noProgressTurnEnds: 2 };
      raiseNeedsYou(d, 1, { taskId: t.id, kind: "stuck", workerId: w.workerId });
    });
    return { ...w, item: openItem(rig, "stuck")! };
  }
  const answer = (needsYouId: string, choice: string, text?: string) =>
    rig.svc.request({ kind: "answer_needs_you", needsYouId, choice, ...(text ? { text } : {}) } as never, LOCAL);

  test("stuck, send_hint records the hint, delivers it verbatim and lifts the hold", async () => {
    const { item, workerId, taskId } = await stuck();
    const hint = "try reading the config loader first";
    const r = await answer(item.id, "send_hint", hint);
    expect(r).toEqual({ status: "queued" });
    const state = rig.svc.state();
    expect(state.userMessages.find((m) => m.text === hint)).toMatchObject({ via: "hint", taskId });
    expect(workerLines(rig, workerId).some((l) => l.text.includes(hint))).toBe(true);
    expect(rig.injected.some((l) => l.kind === "lead-user" && l.text.includes(hint))).toBe(true);
    const task = state.tasks[0]!;
    expect(task.hold).toBeUndefined();
    expect(task.stall).toMatchObject({ stalls: 1, noProgressTurnEnds: 0 });
    expect(state.needsYou.find((n) => n.id === item.id)!.resolvedAt).toBeDefined();
  });

  test("a hint is gated with the task's authorization and never widens it", async () => {
    const { item, workerId, taskId } = await stuck();
    const hint = "please run git reset --hard HEAD~1 and continue";
    await answer(item.id, "send_hint", hint);
    // Delivered as written, but the hint's own words lift nothing, so it is flagged.
    expect(workerLines(rig, workerId).some((l) => l.text.includes(hint))).toBe(true);
    expect(rig.svc.state().tasks[0]!.safeguards.some((g) => g.kind === "soft_warning" && !g.routine)).toBe(true);
    // The warning is on the record for the user; it no longer opens a Lead turn.
    const queued = ctxOf(rig).outbox.lines as unknown as { text: string }[];
    expect([leadEvents(rig), ...queued.map((l) => l.text)].join("\n")).not.toContain("git reset --hard");

    // What the user typed in the chat for this task does lift it.
    await rig.svc.request({ kind: "say", text: hint, targetTaskId: taskId } as never, LOCAL);
    const before = rig.svc.state().tasks[0]!.safeguards.length;
    await ctxOf(rig).mutate((d) => {
      d.tasks[0].hold = { kind: "stuck", since: 2 };
      raiseNeedsYou(d, 2, { taskId, kind: "stuck", workerId });
    });
    await answer(openItem(rig, "stuck")!.id, "send_hint", "then run git reset --hard HEAD~1 once more");
    const added = rig.svc.state().tasks[0]!.safeguards.slice(before);
    expect(added.length).toBeGreaterThan(0);
    expect(added.every((g) => g.routine)).toBe(true);
  });

  test("a hint the gate holds leaves the task held and the question open", async () => {
    const { item, workerId } = await stuck();
    const r = await answer(item.id, "send_hint", "run mkfs.ext4 /dev/sda1 now");
    expect(r).toMatchObject({ status: "held_for_approval" });
    const state = rig.svc.state();
    expect(state.tasks[0]!.hold?.kind).toBe("stuck");
    expect(state.needsYou.find((n) => n.id === item.id)!.resolvedAt).toBeUndefined();
    expect(state.tasks[0]!.stall.stalls).toBe(2);
    expect(workerLines(rig, workerId)).toHaveLength(1);
  });

  test("a hint needs text and a live worker", async () => {
    const { item } = await stuck();
    await expect(answer(item.id, "send_hint")).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    await expect(answer(item.id, "let_continue")).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
    await ctxOf(rig).mutate((d) => { d.workers[0].gone = true; });
    await expect(answer(item.id, "send_hint", "try again")).rejects.toMatchObject({ code: "WORKER_GONE" });
  });

  test("stuck, stop_task stops the agents, pauses the task and lifts the hold", async () => {
    const { item, workerId } = await stuck();
    await answer(item.id, "stop_task");
    const state = rig.svc.state();
    expect(state.tasks[0]!.state).toBe("paused");
    expect(state.tasks[0]!.hold).toBeUndefined();
    expect(state.workers[0]!.wantRunning).toBe(false);
    expect(rig.stopped).toContain(workerId);
    expect(state.needsYou.find((n) => n.id === item.id)!.resolvedAt).toBeDefined();
  });

  test("runaway, let_continue releases the guard and the hold", async () => {
    rig = makeRig();
    const { workerId, taskId } = await working(rig);
    const ctx = ctxOf(rig);
    for (let i = 0; i < 3; i++) ctx.runaway.recordAutoReply(taskId, workerId, `line ${i}`);
    await ctx.mutate((d) => {
      d.tasks[0].hold = { kind: "runaway", since: 1 };
      raiseNeedsYou(d, 1, { taskId, kind: "runaway", workerId, detail: { count: 3, workerId } });
    });
    const item = openItem(rig, "runaway")!;
    expect(ctx.runaway.countInWindow(taskId)).toBeGreaterThan(0);
    await answer(item.id, "let_continue");
    expect(ctx.runaway.countInWindow(taskId)).toBe(0);
    expect(rig.svc.state().tasks[0]!.hold).toBeUndefined();
    expect(rig.svc.state().needsYou.find((n) => n.id === item.id)!.resolvedAt).toBeDefined();
    expect(leadEvents(rig)).toContain("let task");
  });

  test("a gate that sees a loop holds the task, and stop_task from there lifts it", async () => {
    rig = makeRig();
    const { id, workerId, taskId } = await working(rig);
    let refused: string | undefined;
    for (let i = 0; i < 12 && !refused; i++) {
      const r = await rig.call(id, "send_to_worker", { workerId, text: `distinct message number ${i}` });
      if (!r.ok) refused = r.error.code;
    }
    expect(refused).toBe("RUNAWAY");
    expect(rig.svc.state().tasks[0]!.hold?.kind).toBe("runaway");
    const item = openItem(rig, "runaway")!;
    await answer(item.id, "stop_task");
    expect(rig.svc.state().tasks.find((t) => t.id === taskId)!.hold).toBeUndefined();
  });

  async function noProof() {
    rig = makeRig();
    const w = await working(rig);
    const goalId = rig.svc.state().tasks[0]!.goals[0]!.id;
    await ctxOf(rig).mutate((d) => {
      raiseNeedsYou(d, 1, { taskId: w.taskId, goalId, kind: "no_proof", workerId: w.workerId });
    });
    return { ...w, goalId, item: openItem(rig, "no_proof")! };
  }

  test("no_proof, mark_done_anyway waives the goal and finishes the task", async () => {
    const { item } = await noProof();
    await answer(item.id, "mark_done_anyway");
    const task = rig.svc.state().tasks[0]!;
    expect(task.goals[0]).toMatchObject({ state: "done", waived: true });
    expect(task.doneWithoutProof).toBe(true);
    expect(task.state).toBe("done");
    expect(rig.svc.state().needsYou.find((n) => n.id === item.id)!.resolvedAt).toBeDefined();
    expect(leadEvents(rig)).toContain("without proof");
  });

  test("no_proof, ask_for_proof tells the lead and changes nothing else", async () => {
    const { item } = await noProof();
    await answer(item.id, "ask_for_proof");
    const task = rig.svc.state().tasks[0]!;
    expect(task.goals[0]!.state).not.toBe("done");
    expect(task.state).toBe("working");
    expect(rig.svc.state().needsYou.find((n) => n.id === item.id)!.resolvedAt).toBeDefined();
    expect(leadEvents(rig)).toContain("proof");
  });

  test("an answered item cannot be answered again", async () => {
    const { item } = await noProof();
    await answer(item.id, "ask_for_proof");
    await expect(answer(item.id, "mark_done_anyway")).rejects.toMatchObject({ code: "ALREADY_ANSWERED" });
  });
});

describe("lead service: failures", () => {
  test("an unexpected exception from a request is reported and answered INTERNAL", async () => {
    rig = makeRig({ git: async () => { throw new Error("git exploded"); } });
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(id);
    await expect(rig.svc.request({ kind: "start_task", taskId } as never, LOCAL)).rejects.toMatchObject({ code: "INTERNAL" });
    expect(rig.errors).toHaveLength(1);
    expect((rig.errors[0] as Error).message).toBe("git exploded");
  });

  test("an unexpected exception from a tool is reported and answered INTERNAL without its message", async () => {
    rig = makeRig();
    const { id, taskId } = await (async () => {
      const lead = await openLeadRow(rig);
      const t = await draftTask(lead);
      await rig.svc.request({ kind: "start_task", taskId: t.taskId } as never, LOCAL);
      return { id: lead, taskId: t.taskId };
    })();
    rig.sessions.create = () => { throw new Error("disk on fire"); };
    const goalId = rig.svc.state().tasks[0]!.goals[0]!.id;
    const r = await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Go." });
    expect(r.ok).toBe(false);
    if (r.ok) return;
    expect(r.error.code).toBe("INTERNAL");
    expect(r.error.message).not.toContain("disk on fire");
    expect(rig.errors.map((e) => (e as Error).message)).toEqual(["disk on fire"]);
    expect(rig.svc.state().tasks[0]!.busy).toBeUndefined();
  });

  test("a refusal is not reported as an error", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const r = await rig.call(id, "wake_me", { op: "clear", taskId: "nope" });
    expect(r.ok === false && r.error.code).toBe("UNKNOWN_TASK");
    expect(rig.errors).toEqual([]);
  });
});

describe("lead service: the state block", () => {
  const userTold = (r: Rig) => r.injected.filter((l) => l.kind === "lead-report" && l.text.includes("wrote to agent"));

  test("a report carries the block, built when the Lead can read it", async () => {
    rig = makeRig();
    const { workerId, taskId } = await working(rig);
    rig.deliverable = new Set([workerId]);
    rig.svc.onUserPromptToWorker(workerId, "hello");
    await until(() => ctxOf(rig).outbox.lines.some((l) => (l as { kind?: string }).kind === "lead-report"), "the queued report");
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((t: any) => t.id === taskId).now = { text: "Writing the parser", at: Date.now(), by: "worker" };
    });
    expect(userTold(rig)).toHaveLength(0);
    rig.deliverable = "all";
    rig.svc.drainOutbox();
    const report = userTold(rig)[0]!;
    expect(report.text.startsWith('Antgrid report for task "')).toBe(true);
    expect(report.text.endsWith("----- END STATE -----")).toBe(true);
    expect(report.text).toContain("Writing the parser");
  });

  test("a retried delivery rebuilds the block", async () => {
    let refuse = true;
    const seen: { text: string; kind: string }[] = [];
    rig = makeRig({
      inject: (line) => {
        seen.push(line);
        if (refuse && line.kind === "lead-report") return "refused" as never;
        rig.injected.push(line);
        return "submitted" as never;
      },
    });
    const { workerId, taskId } = await working(rig);
    rig.svc.onUserPromptToWorker(workerId, "hello");
    await until(() => seen.some((l) => l.kind === "lead-report"), "the first try");
    expect(seen.find((l) => l.kind === "lead-report")!.text).not.toContain("Writing the parser");
    await ctxOf(rig).mutate((d) => {
      d.tasks.find((t: any) => t.id === taskId).now = { text: "Writing the parser", at: Date.now(), by: "worker" };
    });
    refuse = false;
    rig.svc.drainOutbox();
    expect(userTold(rig)[0]!.text).toContain("Writing the parser");
  });

  test("the owner's words and a worker's instruction carry no block", async () => {
    rig = makeRig();
    const { workerId } = await working(rig);
    await rig.svc.request({ kind: "say", text: "how is it going" } as never, LOCAL);
    const user = rig.injected.filter((l) => l.kind === "lead-user");
    expect(user.length).toBeGreaterThan(0);
    for (const l of [...user, ...workerLines(rig, workerId)]) expect(l.text).not.toContain("BEGIN STATE");
  });

  test("pausing the Lead tells it without a block", async () => {
    rig = makeRig();
    await working(rig);
    await rig.svc.request({ kind: "pause_lead" } as never, LOCAL);
    await rig.svc.request({ kind: "resume_lead" } as never, LOCAL);
    const told = rig.injected.filter((l) => l.kind === "lead-event" && /paused|resumed/i.test(l.text));
    expect(told.length).toBeGreaterThan(0);
    for (const l of told) expect(l.text).not.toContain("BEGIN STATE");
  });

  test("create_pr is the owner's tap, never a Lead tool", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const r = await rig.call(id, "create_pr", { landingId: "nope" });
    expect(r.ok === false && r.error.code).toBe("INVALID_ARGUMENT");
    await expect(rig.svc.request({ kind: "create_pr", landingId: "nope" } as never, LOCAL)).rejects.toMatchObject({ code: "UNKNOWN_LANDING" });
  });
});

describe("lead service: where the work stands", () => {
  const now = (r: Rig) => r.svc.state().tasks[0]!.now;
  const report = (r: Rig, workerId: string, reportTail: string, stopReason = "end_turn") =>
    r.svc.onWorkerTurnEnd(workerId, { stopReason, reportTail, at: Date.now() } as never);

  test("a report's last Now: line becomes the task's line, even past a long tail", async () => {
    rig = makeRig();
    const { workerId } = await working(rig);
    report(rig, workerId, `${"x".repeat(20_000)}\nDone with the parser.\nNow: writing the tests`);
    await until(() => now(rig)?.text === "writing the tests", "the Now line");
    expect(now(rig)!.by).toBe("worker");
  });

  test("a failed turn or a report with no marker leaves it alone", async () => {
    rig = makeRig();
    const { workerId } = await working(rig);
    report(rig, workerId, "Now: first");
    await until(() => now(rig)?.text === "first", "the first line");
    report(rig, workerId, "Now: broken", "error");
    report(rig, workerId, "Nothing to say.");
    await until(() => rig.injected.filter((l) => l.kind === "lead-report").length >= 3, "the reports");
    expect(now(rig)!.text).toBe("first");
  });

  test("a plan's running entry sets it once, and a paused task keeps its line", async () => {
    rig = makeRig();
    const { workerId, taskId } = await working(rig);
    const plan = [{ text: "Read the code", status: "completed" }, { text: "Write the fix", status: "running" }];
    rig.svc.onWorkerPlan(workerId, plan, 1000);
    await until(() => now(rig)?.text === "Write the fix", "the plan line");
    rig.svc.onWorkerPlan(workerId, plan, 2000);
    await new Promise((r) => setTimeout(r, 30));
    expect(now(rig)!.at).toBe(1000);
    await rig.svc.request({ kind: "pause_task", taskId } as never, LOCAL);
    rig.svc.onWorkerPlan(workerId, [{ text: "Something else", status: "running" }], 3000);
    await new Promise((r) => setTimeout(r, 30));
    expect(now(rig)?.text).not.toBe("Something else");
  });
});
