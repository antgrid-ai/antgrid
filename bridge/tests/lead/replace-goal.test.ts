import { afterEach, describe, expect, test } from "bun:test";
import { MAX_GOALS_PER_TASK } from "../../src/lead/contracts";
import { LOCAL, makeRig, until, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);

async function say(text: string): Promise<string> {
  const r = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  return String(r.messageId);
}


describe("replace_goal", () => {
  test("swaps a goal atomically and re-points dependents", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const first = rig.svc.state().tasks[0]!.goals[0]!;
    const extra = await say("then also write the docs");
    expect((await rig.call(id, "add_goal", {
      taskId, title: "Docs", quote: "write the docs", userMessageId: extra, dependsOn: [first.id], proof: { kind: "report" }, expects: "the signup fix",
    })).ok).toBe(true);
    const fix = await say("actually fix the signup bug instead");
    const r = await rig.call(id, "replace_goal", {
      goalId: first.id, title: "Signup", quote: "fix the signup bug", userMessageId: fix, proof: { kind: "report" }, expects: "the signup fix",
    });
    expect(r.ok).toBe(true);
    const newId = (r.ok ? (r.result as { newGoalId: string }).newGoalId : "");
    const t = rig.svc.state().tasks[0]!;
    const old = t.goals.find((g) => g.id === first.id)!;
    const neu = t.goals.find((g) => g.id === newId)!;
    expect(old.state).toBe("dropped");
    expect(old.replacedBy).toBe(newId);
    expect(neu.replaces).toBe(first.id);
    expect(neu.addedAfterStart).toBe(true);
    expect(t.goals.find((g) => g.title === "Docs")!.dependsOn).toEqual([newId]);
    expect(t.history.some((h) => h.kind === "goal_replaced")).toBe(true);
  });

  test("tells a running worker with both quotes", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const first = rig.svc.state().tasks[0]!.goals[0]!;
    const fix = await say("fix the signup bug instead");
    const r = await rig.call(id, "replace_goal", {
      goalId: first.id, title: "Signup", quote: "fix the signup bug", userMessageId: fix, proof: { kind: "report" }, expects: "the signup fix",
    });
    expect(r.ok).toBe(true);
    if (r.ok) expect((r.result as { told: unknown[] }).told).toEqual([{ workerId: rig.svc.state().workers[0]!.sessionId, status: "queued" }]);
    await until(() => rig.injected.some((l) => l.text.includes("The user changed a goal")), "the relay");
    const line = rig.injected.find((l) => l.text.includes("The user changed a goal"))!.text;
    expect(line).toContain("fix bug number 1");
    expect(line).toContain("fix the signup bug");
    void taskId;
  });

  test("a task that has not started tells nobody", async () => {
    rig = makeRig();
    const { id } = await working(rig);
    await rig.call(id, "change_task", { taskId: rig.svc.state().tasks[0]!.id, op: "pause" });
    const first = rig.svc.state().tasks[0]!.goals[0]!;
    const fix = await say("fix the signup bug instead");
    const r = await rig.call(id, "replace_goal", {
      goalId: first.id, title: "Signup", quote: "fix the signup bug", userMessageId: fix, proof: { kind: "report" }, expects: "the signup fix",
    });
    expect(r.ok).toBe(true);
    if (r.ok) expect((r.result as { told: unknown[] }).told).toEqual([]);
  });

  test("an unbound correction can be the quote and becomes bound to the task", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const first = rig.svc.state().tasks[0]!.goals[0]!;
    const fix = await say("fix the signup bug instead");
    expect((await rig.call(id, "replace_goal", {
      goalId: first.id, title: "Signup", quote: "fix the signup bug", userMessageId: fix, proof: { kind: "report" }, expects: "the signup fix",
    })).ok).toBe(true);
    const m = rig.svc.state().userMessages.find((x) => x.id === fix)!;
    expect(m.taskId).toBe(taskId);
    expect(m.binding).toBe("lead");
  });

  test("refuses a dropped goal and a bad quote", async () => {
    rig = makeRig();
    const { id } = await working(rig);
    const first = rig.svc.state().tasks[0]!.goals[0]!;
    const fix = await say("fix the signup bug instead");
    const base = { goalId: first.id, title: "Signup", quote: "fix the signup bug", userMessageId: fix };
    expect(code(await rig.call(id, "replace_goal", { ...base, quote: "not there", proof: { kind: "report" }, expects: "the signup fix" }))).toBe("QUOTE_NOT_FOUND");
    expect((await rig.call(id, "replace_goal", { ...base, proof: { kind: "report" }, expects: "the signup fix" })).ok).toBe(true);
    expect(code(await rig.call(id, "replace_goal", { ...base, proof: { kind: "report" }, expects: "the signup fix" }))).toBe("GOAL_FINISHED");
  });

  test("a task has at most one merge goal, and a replacement may itself be the merge goal", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const first = rig.svc.state().tasks[0]!.goals[0]!;
    const fix = await say("fix the signup bug instead, then merge it into main");
    const merge = { kind: "merge", into: "main" };
    const extra = await rig.call(id, "add_goal", {
      taskId, title: "Merge", quote: "merge it into main", userMessageId: fix, proof: merge, expects: "the merge commit",
    });
    expect(extra.ok).toBe(true);
    expect(code(await rig.call(id, "replace_goal", {
      goalId: first.id, title: "Signup", quote: "fix the signup bug", userMessageId: fix, proof: merge, expects: "the merge commit",
    }))).toBe("INVALID_ARGUMENT");
  });

  test("refuses when the stored goals are at the cap, dropped ones included", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const first = rig.svc.state().tasks[0]!.goals[0]!;
    await (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => void): Promise<void> } }).ctx.mutate((d) => {
      const t = d.tasks.find((x: any) => x.id === taskId);
      while (t.goals.length < MAX_GOALS_PER_TASK) {
        t.goals.push({ ...first, id: `g-${t.goals.length}`, state: "dropped", dependsOn: [] });
      }
    });
    const fix = await say("fix the signup bug instead");
    expect(code(await rig.call(id, "replace_goal", {
      goalId: first.id, title: "Signup", quote: "fix the signup bug", userMessageId: fix, proof: { kind: "report" }, expects: "the signup fix",
    }))).toBe("TASK_FULL");
    expect(rig.svc.state().tasks[0]!.goals.find((g) => g.id === first.id)!.state).not.toBe("dropped");
  });

  test("refuses while the task is busy", async () => {
    rig = makeRig();
    const { id, taskId } = await working(rig);
    const first = rig.svc.state().tasks[0]!.goals[0]!;
    const fix = await say("fix the signup bug instead");
    await (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => void): Promise<void> } }).ctx.mutate((d) => {
      d.tasks.find((t: any) => t.id === taskId).busy = { op: "start_worker", attemptId: "a", since: 1 };
    });
    expect(code(await rig.call(id, "replace_goal", {
      goalId: first.id, title: "Signup", quote: "fix the signup bug", userMessageId: fix, proof: { kind: "report" }, expects: "the signup fix",
    }))).toBe("TASK_BUSY");
  });
});

