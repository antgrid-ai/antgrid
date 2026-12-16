import { afterEach, describe, expect, test } from "bun:test";
import { LOCAL, makeRig, provenTask, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);
const ctxOf = () => (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => unknown, o?: unknown): Promise<unknown> } }).ctx;

async function say(text: string): Promise<string> {
  const r = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  return String(r.messageId);
}

async function started() {
  rig = makeRig();
  return provenTask(rig, { merge: false });
}

const workers = () => rig.svc.state().workers;
const addGoal = async (id: string, taskId: string) => {
  const m = await say("also make bun test pass in the signup folder");
  return rig.call(id, "add_goal", {
    taskId,
    title: "Signup tests",
    quote: "make bun test pass",
    userMessageId: m,
    proof: { kind: "report" },
    expects: "bun test passing in the signup folder",
  });
};

describe("a goal added after Start reaches the task's one agent", () => {
  test("the goal is added, the agent is told what it expects", async () => {
    const t = await started();
    const r = await addGoal(t.id, t.taskId);
    expect(r.ok).toBe(true);
    const out = r.ok ? (r.result as { goalId: string; attachedTo: string; told: { status: string } }) : undefined!;
    expect(out.attachedTo).toBe(t.workerId);
    expect(out.told.status).toBe("queued");
    expect(t.task().goals.some((g) => g.id === out.goalId)).toBe(true);
    await until(() => rig.injected.some((l) => l.text.includes("The user added a goal to your task")), "the line to the agent");
    const line = rig.injected.find((l) => l.text.includes("The user added a goal to your task"))!.text;
    expect(line).toContain("make bun test pass");
    expect(line).toContain("bun test passing in the signup folder");
  });

  test("a stopped agent is restarted first, then told", async () => {
    const t = await started();
    await ctxOf().mutate((d) => {
      d.workers[0].wantRunning = false;
      d.workers[0].stoppedAt = 1;
    });
    rig.rows.get(t.workerId)!.running = false;
    const r = await addGoal(t.id, t.taskId);
    expect(r.ok).toBe(true);
    expect(r.ok && (r.result as { attachedTo: unknown }).attachedTo).toBe(t.workerId);
    expect(workers()[0]!.wantRunning).toBe(true);
  });

  test("the user's Add goal tells the agent and the Lead says so", async () => {
    const t = await started();
    await rig.svc.request({ kind: "add_goal", taskId: t.taskId, text: "also update the readme" } as never, LOCAL);
    await until(() => rig.injected.some((l) => l.text.includes("Antgrid told its agent")), "the event");
    await until(() => rig.injected.some((l) => l.text.includes("The user added a goal to your task")), "the line to the agent");
  });

  test("a held task could not tell its agent, and the Lead is told to send it", async () => {
    const t = await started();
    await ctxOf().mutate((d) => (d.tasks[0].hold = { kind: "lead_stopped", since: 1 }));
    const r = await rig.svc.request({ kind: "add_goal", taskId: t.taskId, text: "also update the readme" } as never, LOCAL);
    expect(r.goalId).toBeDefined();
    await until(() => rig.injected.some((l) => l.text.includes("The user added goal")), "the event");
    const line = rig.injected.find((l) => l.text.includes("The user added goal"))!.text;
    expect(line).not.toContain("gave it to its agent");
    expect(line).toContain("could not tell its agent");
  });

  test("a task with no agent yet tells nobody", async () => {
    rig = makeRig();
    const t = await provenTask(rig, { merge: false });
    await ctxOf().mutate((d) => (d.workers[0].gone = true));
    const r = await addGoal(t.id, t.taskId);
    expect(r.ok && (r.result as { attachedTo: unknown }).attachedTo).toBeNull();
  });
});

describe("a goal added to a done task reopens it for its ending", () => {
  async function done() {
    const t = await started();
    await ctxOf().mutate((d) => {
      d.tasks[0].goals[0].state = "done";
      d.tasks[0].state = "done";
      d.tasks[0].finishedAt = Date.now();
    });
    return t;
  }

  test("the task is working again, marked as reopened, and the agent is told", async () => {
    const t = await done();
    const r = await addGoal(t.id, t.taskId);
    expect(r.ok).toBe(true);
    expect(r.ok && (r.result as { reopened?: boolean }).reopened).toBe(true);
    expect(t.task().state).not.toBe("done");
    expect(t.task().reopenedAfterDone).toBeDefined();
    await until(() => rig.injected.some((l) => l.text.includes("The user added a goal to your task")), "the line to the agent");
  });

  test("a closed task is gone and takes nothing", async () => {
    const t = await done();
    await ctxOf().mutate((d) => (d.tasks[0].closedAt = Date.now()));
    expect(code(await addGoal(t.id, t.taskId))).toBe("UNKNOWN_TASK");
  });
});
