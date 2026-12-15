import { afterEach, describe, expect, test } from "bun:test";
import { LOCAL, fakeProofRun, makeRig, proofSeams, provenTask, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);
const ctxOf = () => (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => unknown, o?: unknown): Promise<unknown> } }).ctx;

async function say(text: string): Promise<string> {
  const r = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  return String(r.messageId);
}

async function started() {
  rig = makeRig({ ...proofSeams(fakeProofRun()) });
  return provenTask(rig, { merge: false });
}

const workers = () => rig.svc.state().workers;
const addCommandsGoal = async (id: string, taskId: string) => {
  const m = await say("also make bun test pass in the signup folder");
  return rig.call(id, "add_goal", {
    taskId,
    title: "Signup tests",
    quote: "make bun test pass",
    userMessageId: m,
    proof: { kind: "commands", commands: ["bun test"] },
  });
};

describe("a goal added after Start reaches the running agent", () => {
  test("one live agent: the goal is attached, the agent is told, and run_proof works", async () => {
    const t = await started();
    const r = await addCommandsGoal(t.id, t.taskId);
    expect(r.ok).toBe(true);
    const out = r.ok ? (r.result as { goalId: string; attachedTo: string; told: { status: string } }) : undefined!;
    expect(out.attachedTo).toBe(t.workerId);
    expect(out.told.status).toBe("queued");
    expect(workers()[0]!.goalIds).toContain(out.goalId);
    expect(t.task().goals.find((g) => g.id === out.goalId)!.state).toBe("active");
    await until(() => rig.injected.some((l) => l.text.includes("The user added a goal to your task")), "the line to the agent");
    const line = rig.injected.find((l) => l.text.includes("The user added a goal to your task"))!.text;
    expect(line).toContain("make bun test pass");
    expect(line).toContain("`bun test`");
    const proof = await rig.call(t.id, "run_proof", { goalId: out.goalId });
    expect(proof.ok).toBe(true);
    await until(() => t.task().busy === undefined, "the proof run");
  });

  test("two live agents: nothing is guessed, the result lists them, run_proof says how to fix it", async () => {
    const t = await started();
    const second = await rig.call(t.id, "start_worker", {
      taskId: t.taskId, goalIds: [t.goalId], tool: "claude-code", name: "Second", instruction: "Help.",
    });
    expect(second.ok).toBe(true);
    const r = await addCommandsGoal(t.id, t.taskId);
    expect(r.ok).toBe(true);
    const out = r.ok ? (r.result as { goalId: string; attachedTo: string | null; workers: string[] }) : undefined!;
    expect(out.attachedTo).toBeNull();
    expect(out.workers).toHaveLength(2);
    const refused = await rig.call(t.id, "run_proof", { goalId: out.goalId });
    expect(code(refused)).toBe("PROOF_MISSING");
    expect(!refused.ok && refused.error.message).toContain("send_to_worker and goalIds");

    const target = workers()[1]!.sessionId;
    const sent = await rig.call(t.id, "send_to_worker", { workerId: target, text: "Please own the signup goal.", goalIds: [out.goalId] });
    expect(sent.ok).toBe(true);
    expect(workers().find((w) => w.sessionId === target)!.goalIds).toContain(out.goalId);
    expect((await rig.call(t.id, "run_proof", { goalId: out.goalId })).ok).toBe(true);
    await until(() => t.task().busy === undefined, "the proof run");
  });

  test("a stopped only agent takes nothing", async () => {
    const t = await started();
    await ctxOf().mutate((d) => (d.workers[0].wantRunning = false));
    const r = await addCommandsGoal(t.id, t.taskId);
    expect(r.ok && (r.result as { attachedTo: unknown }).attachedTo).toBeNull();
    expect(workers()[0]!.goalIds).toEqual([t.goalId]);
  });

  test("the user's Add goal tells the Lead to send it when the agent could not be told", async () => {
    const t = await started();
    await ctxOf().mutate((d) => (d.tasks[0].hold = { kind: "stuck", since: 1 }));
    const r = await rig.svc.request({ kind: "add_goal", taskId: t.taskId, text: "also update the readme" } as never, LOCAL);
    expect(r.goalId).toBeDefined();
    await until(() => rig.injected.some((l) => l.text.includes("added goal")), "the event");
    const line = rig.injected.find((l) => l.text.includes("added goal"))!.text;
    expect(line).not.toContain("gave it to its agent");
    expect(line).toContain("could not tell its agent");
    expect(line).toContain("send_to_worker");
  });

  test("the user's Add goal attaches and says so in the event", async () => {
    const t = await started();
    const r = await rig.svc.request({ kind: "add_goal", taskId: t.taskId, text: "also update the readme" } as never, LOCAL);
    const goalId = String(r.goalId);
    expect(workers()[0]!.goalIds).toContain(goalId);
    await until(() => rig.injected.some((l) => l.text.includes("Antgrid gave it to its agent")), "the event");
    await until(() => rig.injected.some((l) => l.text.includes("The user added a goal to your task")), "the line to the agent");
  });

  test("replace_goal gives the new goal to the one agent when nobody held the old one", async () => {
    const t = await started();
    const first = await addCommandsGoal(t.id, t.taskId);
    const oldId = first.ok ? (first.result as { goalId: string }).goalId : "";
    await ctxOf().mutate((d) => {
      d.workers[0].goalIds = d.workers[0].goalIds.filter((x: string) => x !== oldId);
    });
    const m = await say("actually make bun test pass in the login folder");
    const r = await rig.call(t.id, "replace_goal", {
      goalId: oldId, title: "Login tests", quote: "make bun test pass", userMessageId: m, proof: { kind: "commands", commands: ["bun test"] },
    });
    expect(r.ok).toBe(true);
    const newId = r.ok ? (r.result as { newGoalId: string }).newGoalId : "";
    expect(workers()[0]!.goalIds).toContain(newId);
  });

  test("a paused task tells nobody", async () => {
    const t = await started();
    await rig.call(t.id, "change_task", { taskId: t.taskId, op: "pause" });
    const r = await addCommandsGoal(t.id, t.taskId);
    expect(r.ok && (r.result as { attachedTo: unknown }).attachedTo).toBeNull();
  });
});

describe("send_to_worker goalIds", () => {
  test("refuses a goal of another task, a done goal, the merge goal and a full agent", async () => {
    rig = makeRig({ ...proofSeams(fakeProofRun()) });
    const t = await provenTask(rig);
    const w = t.workerId;
    expect(code(await rig.call(t.id, "send_to_worker", { workerId: w, text: "x", goalIds: ["nope"] }))).toBe("UNKNOWN_GOAL");
    expect(code(await rig.call(t.id, "send_to_worker", { workerId: w, text: "x", goalIds: [t.mergeGoalId!] }))).toBe("INVALID_ARGUMENT");
    await ctxOf().mutate((d) => (d.tasks[0].goals.find((g: any) => g.id === t.goalId).state = "done"));
    expect(code(await rig.call(t.id, "send_to_worker", { workerId: w, text: "x", goalIds: [t.goalId] }))).toBe("GOAL_FINISHED");
    await ctxOf().mutate((d) => {
      d.tasks[0].goals.find((g: any) => g.id === t.goalId).state = "open";
      d.workers[0].goalIds = Array.from({ length: 10 }, (_, i) => `held-${i}`);
    });
    expect(code(await rig.call(t.id, "send_to_worker", { workerId: w, text: "x", goalIds: [t.goalId] }))).toBe("INVALID_ARGUMENT");
  });

  test("a held task attaches nothing", async () => {
    const t = await started();
    const added = await addCommandsGoal(t.id, t.taskId);
    const goalId = added.ok ? (added.result as { goalId: string }).goalId : "";
    await ctxOf().mutate((d) => {
      d.workers[0].goalIds = d.workers[0].goalIds.filter((x: string) => x !== goalId);
      d.tasks[0].hold = { kind: "stuck", since: 1 };
    });
    const r = await rig.call(t.id, "send_to_worker", { workerId: t.workerId, text: "x", goalIds: [goalId] });
    expect(code(r)).toBe("TASK_HELD");
    expect(workers()[0]!.goalIds).not.toContain(goalId);
  });
});
