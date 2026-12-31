import { afterEach, describe, expect, test } from "bun:test";
import { runIdleCheck } from "../../src/lead/commands/idle-check";
import { cancelWake } from "../../src/lead/commands/wake";
import { LEAD_TOOL_SPECS, LeadActionSchema } from "../../src/lead/contracts";
import { liveDecisionsFor, workersToSync } from "../../src/lead/decisions";
import { LeadPushPlanner } from "../../src/lead/push";
import { leadStateView } from "../../src/lead/state-header";
import { renderLeadStateBlock, renderWorkerPreamble } from "../../src/lead/templates";
import { buildLeadStateWire, buildLeadTaskDetail } from "../../src/lead/wire";
import type { LeadCtx } from "../../src/lead/service";
import { LOCAL, REMOTE, draftTask, makeRig, openLeadRow, until, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = (r: Rig) => (r.svc as unknown as { ctx: LeadCtx & { idleTold: Set<string> } }).ctx;
const leadEvents = (r: Rig) => r.injected.filter((l) => l.kind === "lead-event").map((l) => l.text).join("\n");
const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);
const stateBlock = (taskId: string) => renderLeadStateBlock(leadStateView(rig.svc.state(), [taskId], Date.now())!);

const question = { text: "Which login?", options: [{ label: "Web", recommended: true }, { label: "Mobile" }] };

async function askAbout(leadId: string, taskId: string): Promise<void> {
  const r = await rig.call(leadId, "ask_user", { taskId, questions: [question], aboutMessageIds: [] });
  expect(r.ok).toBe(true);
}

describe("worker preamble report lines", () => {
  test("every kind of worker is asked for Not verified and Not done before the closing Now line", () => {
    const managed = renderWorkerPreamble({ checkoutPath: "/w", branch: "b", baseBranch: "main", evidenceDir: "/e" }).split("\n");
    const folder = renderWorkerPreamble({ checkoutPath: "/p", place: "read_only_folder", evidenceDir: "/e" }).split("\n");
    for (const lines of [managed, folder]) {
      const report = lines.at(-1)!;
      expect(report).toContain('"Not verified: <what you could not check, or none>"');
      expect(report).toContain('"Not done: <what is left and why, or none>"');
      expect(report).toContain("usage limit and when it resets");
      expect(report.indexOf("Not done")).toBeLessThan(report.indexOf("Make its last line Now:"));
    }
  });
});

describe("open cards are shown to the Lead", () => {
  test("user_returned and nothing_running name what waits on the user, and stay silent when nothing does", async () => {
    rig = makeRig();
    const { id, taskId, workerId } = await working(rig);
    await rig.svc.request({ kind: "step_in", sessionId: workerId } as never, LOCAL);
    await rig.svc.request({ kind: "return_to_lead", sessionId: workerId } as never, LOCAL);
    expect(leadEvents(rig)).toContain("returned control of the agent");
    expect(leadEvents(rig)).not.toContain("Waiting on the user");

    const other = await draftTask(rig, id, 2);
    await askAbout(id, other.taskId);
    await rig.svc.request({ kind: "step_in", sessionId: workerId } as never, LOCAL);
    await rig.svc.request({ kind: "return_to_lead", sessionId: workerId } as never, LOCAL);
    expect(leadEvents(rig)).toContain('Waiting on the user: task "Fix bug 2": your question to the user.');

    rig.rows.get(workerId)!.running = false;
    await ctxOf(rig).mutate((d) => { d.workers[0]!.wantRunning = false; });
    runIdleCheck(ctxOf(rig));
    await until(() => rig.injected.some((l) => l.text.includes("has nothing running") && l.text.includes("Waiting on the user")), "the idle line");
    expect(taskId).toBeTruthy();
  });

  test("the state block lists a task's open cards by what they hold up, and a held agent question is not the user's yet and carries no agent words", async () => {
    rig = makeRig();
    const { id, taskId, workerId } = await working(rig);
    rig.svc.onWorkerQuestion(workerId, { questionId: "q1", kind: "text", prompt: "SECRET-WORDS from the agent" });
    await until(() => rig.svc.state().needsYou.some((n) => n.kind === "worker_question"), "the worker question");
    await askAbout(id, taskId);
    const block = stateBlock(taskId);
    expect(block).toContain("Waiting on the user: your question to the user");
    expect(block).not.toContain("SECRET-WORDS");
    const state = await rig.call(id, "get_state", {});
    expect(JSON.stringify(state)).not.toContain("SECRET-WORDS");
    expect(JSON.stringify(state)).toContain('"waitingOnUser":["your question to the user"]');
  });
});

describe("ask_user waits", () => {
  test("the description says silence is never an answer and no instruction assumes after no answer", () => {
    const text = LEAD_TOOL_SPECS.find((t) => t.name === "ask_user")!.description;
    expect(text).toContain("silence is never an answer");
    expect(text).not.toContain("nobody answers");
  });
});

describe("cancel_wake", () => {
  test("the user clears a pending wake, history records it, and the Lead cannot use the action", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    await rig.call(id, "wake_me", { op: "set", taskId, afterMinutes: 30, note: "check the build" });
    expect(rig.svc.state().tasks[0]!.wake).toBeDefined();
    await expect(cancelWake(ctxOf(rig), "lead", { taskId })).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
    expect(rig.svc.state().tasks[0]!.wake).toBeDefined();

    const r = await rig.svc.request({ kind: "cancel_wake", taskId } as never, LOCAL);
    expect(r).toMatchObject({ cleared: true });
    const task = rig.svc.state().tasks[0]!;
    expect(task.wake).toBeUndefined();
    expect(task.history.some((h) => h.kind === "wake_cleared" && h.text === "The user cancelled the orchestrator's wake.")).toBe(true);
    expect(leadEvents(rig)).toContain('The user cancelled your wake for task');
    expect(leadEvents(rig)).toContain("check the build");
    const told = rig.injected.length;
    expect(await rig.svc.request({ kind: "cancel_wake", taskId } as never, LOCAL)).toMatchObject({ cleared: false });
    expect(rig.injected.length).toBe(told);
    expect(LEAD_TOOL_SPECS.some((t) => (t.name as string) === "cancel_wake")).toBe(false);
  });

  test("the action takes a task id and nothing else", () => {
    expect(LeadActionSchema.safeParse({ kind: "cancel_wake", taskId: "t" }).success).toBe(true);
    expect(LeadActionSchema.safeParse({ kind: "cancel_wake" }).success).toBe(false);
    expect(LeadActionSchema.safeParse({ kind: "cancel_wake", taskId: "t", x: 1 }).success).toBe(false);
  });
});

describe("decisions about how the Lead reports", () => {
  const said = async (text: string) => String((await rig.svc.request({ kind: "say", text } as never, LOCAL)).messageId);

  test("a lead-scope decision is stored, shown to the Lead, and never sent to an agent", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const msg = await said("Only tell me when something is finished, I get too many pings.");
    const r = await rig.call(id, "record_decision", {
      taskId: null, text: "Report only finished work", quote: "Only tell me when something is finished", userMessageId: msg, scope: "lead",
      why: { quote: "I get too many pings", userMessageId: msg },
    });
    expect(r).toMatchObject({ ok: true, result: { scope: "lead", taskId: null, unused: false, workersToUpdate: 0 } });
    const d = rig.svc.state().decisions[0]!;
    expect(d).toMatchObject({ scope: "lead", taskId: null, scopeBy: "lead", state: "live" });
    expect(liveDecisionsFor(rig.svc.state(), taskId)).toEqual([]);
    expect(workersToSync(rig.svc.state(), "all")).toEqual([]);
    expect(rig.svc.wire().decisions.find((x) => x.id === d.id)).toMatchObject({ scope: "lead", state: "live" });
    expect(stateBlock(taskId)).toContain("How the user wants you to report: Report only finished work");
    expect(JSON.stringify(await rig.call(id, "get_state", {}))).toContain('"reportingDecisions":[{');
    const toWorker = rig.injected.filter((l) => l.sessionId !== id && l.text.includes("Report only finished work"));
    expect(toWorker).toEqual([]);
  });

  test("it names no task, and the user can undo it or move it to another scope", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const msg = await said("Only tell me when something is finished.");
    const body = { text: "Report only finished work", quote: "Only tell me when something is finished", userMessageId: msg, scope: "lead" };
    expect(code((await rig.call(id, "record_decision", { ...body, taskId })) as never)).toBe("INVALID_ARGUMENT");
    await rig.call(id, "record_decision", { ...body, taskId: null });
    const did = rig.svc.state().decisions[0]!.id;
    await rig.svc.request({ kind: "set_decision_scope", decisionId: did, scope: "task", taskId } as never, LOCAL);
    expect(rig.svc.state().decisions[0]).toMatchObject({ scope: "task", taskId });
    await rig.svc.request({ kind: "set_decision_scope", decisionId: did, scope: "lead" } as never, LOCAL);
    expect(rig.svc.state().decisions[0]).toMatchObject({ scope: "lead", taskId: null });
    expect(leadEvents(rig)).toContain("apply to how you report to the user");
    await rig.svc.request({ kind: "undo_decision", decisionId: did } as never, LOCAL);
    expect(rig.svc.state().decisions[0]!.state).toBe("undone");
  });
});

describe("quiet pushes", () => {
  test("the user mutes done and exit pushes; the setting is on the wire and only those two kinds exist", async () => {
    rig = makeRig();
    await openLeadRow(rig);
    expect(rig.svc.wire().lead!.quietPushes).toEqual([]);
    await rig.svc.request({ kind: "set_quiet_pushes", kinds: ["done", "worker_exited"] } as never, REMOTE);
    expect(rig.svc.wire().lead!.quietPushes).toEqual(["done", "worker_exited"]);
    await rig.svc.request({ kind: "set_quiet_pushes", kinds: [] } as never, LOCAL);
    expect(rig.svc.wire().lead!.quietPushes).toEqual([]);
    for (const kind of ["needs_you", "approval", "lead_question", "lead_stopped", "lead_unavailable"]) {
      expect(LeadActionSchema.safeParse({ kind: "set_quiet_pushes", kinds: [kind] }).success).toBe(false);
    }
  });

  function planner(quiet: string[]) {
    const wire = {
      quiet: false, lead: { sessionId: "L", quietPushes: quiet }, approvals: [] as never[], needsYou: [] as Record<string, unknown>[],
      tasks: [{ id: "T", title: "Task", state: "working" }] as Record<string, unknown>[], todos: { items: [] }, at: 1,
    };
    let fire: () => void = () => {};
    const sent: { leadEvent?: string }[] = [];
    const p = new LeadPushPlanner({
      api: { wire: () => wire as never, state: () => ({ tasks: wire.tasks, approvals: [], needsYou: wire.needsYou }) as never, onChange: (f: () => void) => { fire = f; return () => {}; } },
      projectLabel: () => "p",
      send: (c) => sent.push(c),
    });
    p.seed();
    const tick = async () => { fire(); await Promise.resolve(); await Promise.resolve(); };
    return { wire, sent, tick };
  }

  test("a muted kind sends nothing; a request for the user's answer is sent whatever is muted", async () => {
    const r = planner(["done", "worker_exited"]);
    r.wire.tasks[0]!.state = "done";
    r.wire.needsYou.push({ id: "n1", kind: "worker_exited", taskId: "T", since: 1 });
    r.wire.needsYou.push({ id: "n2", kind: "worker_question", taskId: "T", since: 1 });
    r.wire.needsYou.push({ id: "n3", kind: "lead_stopped", taskId: null, since: 1 });
    await r.tick();
    expect(r.sent.map((s) => s.leadEvent).sort()).toEqual(["lead_stopped", "needs_you"]);

    const open = planner([]);
    open.wire.tasks[0]!.state = "done";
    open.wire.needsYou.push({ id: "n1", kind: "worker_exited", taskId: "T", since: 1 });
    await open.tick();
    expect(open.sent.map((s) => s.leadEvent).sort()).toEqual(["done", "worker_exited"]);
  });
});

describe("a held task's reason", () => {
  test("the user's pause keeps its reason on the task, STATE, the event and the wire, and resume clears it", async () => {
    rig = makeRig();
    const { taskId } = await working(rig);
    await rig.svc.request({ kind: "pause_task", taskId, waitingOn: "  the design review\nnext week " } as never, LOCAL);
    const task = rig.svc.state().tasks[0]!;
    expect(task).toMatchObject({ state: "paused", waitingOn: "the design review next week" });
    expect((rig.svc.wire().tasks[0] as { waitingOn?: string }).waitingOn).toBe("the design review next week");
    expect(buildLeadTaskDetail(rig.svc.state(), taskId).waitingOn).toBe("the design review next week");
    expect(stateBlock(taskId)).toContain("paused, waiting on: the design review next week");
    expect(leadEvents(rig)).toContain("paused task");
    expect(leadEvents(rig)).toContain("Waiting on: the design review next week.");
    expect(task.history.some((h) => h.kind === "task_paused" && h.text.includes("the design review"))).toBe(true);

    await rig.svc.request({ kind: "resume_task", taskId } as never, LOCAL);
    expect(rig.svc.state().tasks[0]!.waitingOn).toBeUndefined();
    expect(stateBlock(taskId)).not.toContain("waiting on:");
  });

  test("a pause without a reason stores none, a reason is bounded, and the Lead's pause may carry one", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    await rig.svc.request({ kind: "pause_task", taskId } as never, LOCAL);
    expect(rig.svc.state().tasks[0]!.waitingOn).toBeUndefined();
    expect(LeadActionSchema.safeParse({ kind: "pause_task", taskId: "t", waitingOn: "x".repeat(121) }).success).toBe(false);
    expect(LeadActionSchema.safeParse({ kind: "pause_task", taskId: "t", waitingOn: "" }).success).toBe(false);
    await rig.svc.request({ kind: "resume_task", taskId } as never, LOCAL);
    const r = await rig.call(id, "change_task", { taskId, op: "pause", waitingOn: "the API key" });
    expect(r.ok).toBe(true);
    expect(rig.svc.state().tasks[0]).toMatchObject({ state: "paused", waitingOn: "the API key" });
  });

  test("a reason suppresses nothing: the paused task still reaches the wire and the Lead's view", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    await rig.svc.request({ kind: "pause_task", taskId, waitingOn: "legal" } as never, LOCAL);
    const state = JSON.stringify(await rig.call(id, "get_state", {}));
    expect(state).toContain('"waitingOn":"legal"');
    expect(buildLeadStateWire({ doneCount: 0, state: rig.svc.state(), projectId: "p", now: 1, storeUnreadable: false, storeWriteFailing: false, quiet: false, running: () => true }).tasks).toHaveLength(1);
  });
});
