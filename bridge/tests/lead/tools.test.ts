import { afterEach, describe, expect, test } from "bun:test";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { defaultLeadGit, LEAD_TOOL_SPECS, READ_FILE_MAX_BYTES, READ_FILE_MAX_LINES } from "../../src/lead/contracts";
import { LEAD_TOOLS } from "../../src/lead/tools";
import { LOCAL, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

describe("lead tools", () => {
  test("every spec has a command", () => {
    for (const spec of LEAD_TOOL_SPECS) expect(LEAD_TOOLS.has(spec.name)).toBe(true);
    expect(LEAD_TOOLS.size).toBe(LEAD_TOOL_SPECS.length);
  });

  test("get_state answers for the lead", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const r = await rig.call(id, "get_state");
    expect(r.ok).toBe(true);
    if (r.ok) expect(r.result).toHaveProperty("tasks");
  });

  test("a closed lead's secret stops working", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await rig.svc.request({ kind: "close" } as never, { clientId: "d", local: true } as never);
    const r = await rig.call(id, "get_state");
    expect(r.ok === false && r.error.code).toBe("NOT_THE_LEAD");
  });
});

const TEXT = "please fix the login bug and run bun test";

type Mutator = { mutate(fn: (d: any) => void): Promise<void>; reports: Map<string, string[]> };
const ctxOf = () => (rig.svc as unknown as { ctx: Mutator }).ctx;

async function say(text = TEXT, targetTaskId?: string): Promise<string> {
  const r = await rig.svc.request({ kind: "say", text, ...(targetTaskId ? { targetTaskId } : {}) } as never, LOCAL);
  return String(r.messageId);
}

function taskArgs(msgId: string, over: Record<string, unknown> = {}) {
  return {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msgId],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "report" } }],
    allowedCommands: [], plan: [{ goal: 0, text: "Fix it" }],
    ...over,
  };
}

async function draft(leadId: string, args: Record<string, unknown> = {}) {
  const msgId = await say();
  const r = await rig.call(leadId, "create_task", taskArgs(msgId, args));
  expect(r.ok).toBe(true);
  return { msgId, taskId: rig.svc.state().tasks[0]!.id };
}

async function working(leadId: string) {
  const d = await draft(leadId);
  await rig.svc.request({ kind: "start_task", taskId: d.taskId } as never, LOCAL);
  return { ...d, goalId: rig.svc.state().tasks[0]!.goals[0]!.id };
}

async function withWorker(leadId: string) {
  const w = await working(leadId);
  const r = await rig.call(leadId, "start_worker", {
    taskId: w.taskId, goalIds: [w.goalId], tool: "claude-code", name: "Fixer", instruction: "Fix the bug.",
  });
  expect(r.ok).toBe(true);
  return { ...w, workerId: rig.svc.state().workers[0]!.sessionId };
}

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);

describe("lead tool refusals", () => {
  test("create_task does not take a message the user bound to another task", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draft(id);
    const owned = await say("also handle the logout bug", taskId);
    const r = await rig.call(id, "create_task", taskArgs(owned, {
      goals: [{ title: "Logout", quote: "handle the logout bug", userMessageId: owned, proof: { kind: "report" } }],
    }));
    expect(code(r)).toBe("MESSAGE_NOT_BOUND");
    const m = rig.svc.state().userMessages.find((x) => x.id === owned)!;
    expect(m.taskId).toBe(taskId);
    expect(m.binding).toBe("explicit");
    expect(rig.svc.state().tasks).toHaveLength(1);
  });

  test("replacing a draft keeps the messages the user put on it", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId, msgId } = await draft(id);
    const owned = await say("also handle the logout bug", taskId);
    const r = await rig.call(id, "create_task", taskArgs(msgId, { replaceDraftId: taskId, title: "Fix login properly" }));
    expect(r.ok).toBe(true);
    const m = rig.svc.state().userMessages.find((x) => x.id === owned)!;
    expect(m.taskId).toBe(taskId);
    expect(m.binding).toBe("explicit");
    expect(code(await rig.call(id, "bind_message", { userMessageId: owned, taskId }))).toBe("MESSAGE_NOT_BOUND");
  });

  test("replacing a draft lets go of a message the lead no longer cites", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const first = await say();
    const second = await say("and tidy the login page");
    const both = taskArgs(first, {
      userMessageIds: [first, second],
      goals: [
        { title: "Fix it", quote: "fix the login bug", userMessageId: first, proof: { kind: "report" } },
        { title: "Tidy", quote: "tidy the login page", userMessageId: second, proof: { kind: "report" } },
      ],
      plan: [{ goal: 0, text: "Fix it" }],
    });
    expect((await rig.call(id, "create_task", both)).ok).toBe(true);
    const taskId = rig.svc.state().tasks[0]!.id;
    expect((await rig.call(id, "create_task", taskArgs(first, { replaceDraftId: taskId }))).ok).toBe(true);
    const dropped = rig.svc.state().userMessages.find((x) => x.id === second)!;
    expect(dropped.taskId).toBeNull();
    expect(rig.svc.state().userMessages.find((x) => x.id === first)!.taskId).toBe(taskId);
  });

  test("moving a draft's only message to another task drops the draft", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId: started } = await working(id);
    const { msgId } = await draft(id, { title: "Login again" });
    const draftId = rig.svc.state().tasks.find((t) => t.state === "draft")!.id;
    expect(draftId).not.toBe(started);
    await rig.svc.request({ kind: "rebind_message", userMessageId: msgId, taskId: started } as never, LOCAL);
    expect(rig.svc.state().tasks.map((t) => t.id)).toEqual([started]);
    expect(rig.svc.state().userMessages.find((x) => x.id === msgId)!.taskId).toBe(started);
  });

  test("moving one of a draft's messages keeps the draft", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId: started } = await working(id);
    const { msgId } = await draft(id, { title: "Login again" });
    const draftId = rig.svc.state().tasks.find((t) => t.state === "draft")!.id;
    await say("and the logout bug", draftId);
    await rig.svc.request({ kind: "rebind_message", userMessageId: msgId, taskId: started } as never, LOCAL);
    expect(rig.svc.state().tasks.some((t) => t.id === draftId)).toBe(true);
  });

  test("replaceDraftId on a started task is TASK_NOT_DRAFT", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId, msgId } = await working(id);
    const r = await rig.call(id, "create_task", taskArgs(msgId, { replaceDraftId: taskId }));
    expect(code(r)).toBe("TASK_NOT_DRAFT");
    expect(rig.svc.state().tasks[0]!.state).toBe("working");
  });

  test("an allowed command not quoted from a user message is QUOTE_NOT_FOUND", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msgId = await say();
    const r = await rig.call(id, "create_task", taskArgs(msgId, {
      allowedCommands: [{ command: "bun run deploy", userMessageId: msgId }],
    }));
    expect(code(r)).toBe("QUOTE_NOT_FOUND");
    expect(rig.svc.state().tasks).toHaveLength(0);
    const ok = await rig.call(id, "create_task", taskArgs(msgId, {
      allowedCommands: [{ command: "bun test", userMessageId: msgId }],
    }));
    expect(ok.ok).toBe(true);
  });

  test("a multi-line command is refused by create_task and by request_approval", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msgId = await say("run bun test\nrm -rf x");
    const a = await rig.call(id, "create_task", taskArgs(msgId, {
      goals: [{ title: "Run", quote: "run bun test", userMessageId: msgId, proof: { kind: "report" } }],
      allowedCommands: [{ command: "bun test\nrm -rf x", userMessageId: msgId }],
    }));
    expect(code(a)).toBe("COMMAND_NOT_SINGLE_LINE");
    expect(rig.svc.state().tasks).toHaveLength(0);
    const { taskId } = await working(id);
    const b = await rig.call(id, "request_approval", { taskId, command: "bun test\nrm -rf x", question: "May I?" });
    expect(code(b)).toBe("COMMAND_NOT_SINGLE_LINE");
    expect(rig.svc.state().approvals).toHaveLength(0);
  });

  test("change_task cancel from the lead needs the user's confirmation", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await working(id);
    const r = await rig.call(id, "change_task", { taskId, op: "cancel" });
    expect(code(r)).toBe("NEEDS_CONFIRM");
    expect(rig.svc.state().tasks[0]!.state).toBe("working");
    expect(rig.svc.state().needsYou.some((n) => n.kind === "cancel_confirm" && n.taskId === taskId)).toBe(true);
  });

  test("restart_worker on a running worker is refused", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { workerId } = await withWorker(id);
    expect(rig.rows.get(workerId)!.running).toBe(true);
    expect(code(await rig.call(id, "restart_worker", { workerId }))).toBe("WORKER_RUNNING");
  });

  test("a claimed task answers TASK_BUSY until the claim is released", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId, goalId } = await working(id);
    await ctxOf().mutate((d) => {
      d.tasks.find((t: any) => t.id === taskId).busy = { op: "start_worker", attemptId: "a", since: 1 };
    });
    const worker = { taskId, goalIds: [goalId], tool: "claude-code", name: "F", instruction: "go" };
    expect(code(await rig.call(id, "start_worker", worker))).toBe("TASK_BUSY");
    expect(code(await rig.call(id, "mark_goal_done", { goalId, summary: "done", citation: "x" }))).toBe("TASK_BUSY");
    await ctxOf().mutate((d) => {
      delete d.tasks.find((t: any) => t.id === taskId).busy;
    });
    expect((await rig.call(id, "start_worker", worker)).ok).toBe(true);
  });

  test("an unknown tool and an extra argument key are refused through the route", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    expect(code(await rig.call(id, "rm_rf", {}))).toBe("INVALID_ARGUMENT");
    expect(code(await rig.call(id, "set_now", { taskId: "t", text: "x", extra: 1 }))).toBe("INVALID_ARGUMENT");
    const secret = rig.svc.toolSecret(id)?.secret;
    expect(code(await rig.svc.tool({ terminalId: id, secret }, { toString: 1 }, {}))).toBe("INVALID_ARGUMENT");
  });

  test("read_file stops at the line cap and at the byte cap", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    writeFileSync(join(rig.repo, "many.txt"), Array.from({ length: READ_FILE_MAX_LINES + 50 }, (_, i) => `l${i}`).join("\n"));
    const lines = await rig.call(id, "read_file", { path: "many.txt" });
    expect(lines.ok && lines.result).toMatchObject({ lines: READ_FILE_MAX_LINES, truncated: true });

    writeFileSync(join(rig.repo, "wide.txt"), Array.from({ length: 600 }, () => "x".repeat(900)).join("\n"));
    const bytes = await rig.call(id, "read_file", { path: "wide.txt", limit: READ_FILE_MAX_LINES });
    expect(bytes.ok).toBe(true);
    if (bytes.ok) {
      const r = bytes.result as { text: string; lines: number; truncated: boolean };
      expect(r.truncated).toBe(true);
      expect(r.lines).toBeLessThan(600);
      expect(Buffer.byteLength(r.text)).toBeLessThanOrEqual(READ_FILE_MAX_BYTES);
    }
  });

  test("set_now on a queued task is TASK_NOT_ACTIVE", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draft(id);
    await ctxOf().mutate((d) => {
      d.tasks.find((t: any) => t.id === taskId).state = "queued";
    });
    expect(code(await rig.call(id, "set_now", { taskId, text: "busy" }))).toBe("TASK_NOT_ACTIVE");
  });
});

describe("lead tool evidence", () => {
  test('get_state reports dirtyFiles ["?"] when git status fails', async () => {
    let failStatus = false;
    rig = makeRig({
      git: async (cwd, args) =>
        failStatus && args[0] === "status" ? { exitCode: -1, stdout: "", stderr: "" } : defaultLeadGit(cwd, args),
    });
    const id = await openLeadRow(rig);
    await withWorker(id);
    const workers = (r: Awaited<ReturnType<Rig["call"]>>) => (r.ok ? (r.result as any).tasks[0].workers : []);
    expect(workers(await rig.call(id, "get_state"))[0].dirtyFiles).toEqual([]);
    failStatus = true;
    expect(workers(await rig.call(id, "get_state"))[0].dirtyFiles).toEqual(["?"]);
  });

  test("mark_goal_done with report proof needs a quote found in the worker's report", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { goalId, workerId } = await withWorker(id);
    expect(code(await rig.call(id, "mark_goal_done", { goalId, summary: "done" }))).toBe("CITATION_NOT_FOUND");
    ctxOf().reports.set(workerId, ["I fixed the login bug and all tests pass."]);
    const wrong = await rig.call(id, "mark_goal_done", { goalId, summary: "done", citation: "everything is perfect" });
    expect(code(wrong)).toBe("CITATION_NOT_FOUND");
    expect(rig.svc.state().tasks[0]!.goals[0]!.state).not.toBe("done");
    const ok = await rig.call(id, "mark_goal_done", { goalId, summary: "done", citation: "all tests pass" });
    expect(ok.ok).toBe(true);
    expect(rig.svc.state().tasks[0]!.goals[0]!.state).toBe("done");
  });

  test("a second PROOF_MISSING at the same tip raises no_proof", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msgId = await say();
    const created = await rig.call(id, "create_task", taskArgs(msgId, {
      goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msgId, proof: { kind: "commands", commands: ["bun test"] } }],
      allowedCommands: [{ command: "bun test", userMessageId: msgId }],
    }));
    expect(created.ok).toBe(true);
    const taskId = rig.svc.state().tasks[0]!.id;
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const goalId = rig.svc.state().tasks[0]!.goals[0]!.id;
    const started = await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Fix it." });
    expect(started.ok).toBe(true);

    const noProof = () => rig.svc.state().needsYou.filter((n) => n.kind === "no_proof");
    const done = () => rig.call(id, "mark_goal_done", { goalId, summary: "done" });
    expect(code(await done())).toBe("PROOF_MISSING");
    expect(noProof()).toHaveLength(0);
    expect(code(await done())).toBe("PROOF_MISSING");
    expect(noProof()).toHaveLength(1);
    expect(code(await done())).toBe("PROOF_MISSING");
    expect(noProof()).toHaveLength(1);
  });
});
