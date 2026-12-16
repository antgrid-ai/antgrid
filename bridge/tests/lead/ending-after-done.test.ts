import { afterEach, describe, expect, test } from "bun:test";
import { LOCAL, makeRig, provenTask, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);
const events = () => rig.injected.map((l) => l.text).join("\n");

async function say(text: string): Promise<string> {
  const r = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  return String(r.messageId);
}

// A turn end reads the copy's git state in the background; the report is only usable, and the copy only removable, once that settles.
const report = async (workerId: string, text: string) => {
  rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: text, at: Date.now() });
  await new Promise((r) => setTimeout(r, 150));
};

/** A task whose only goal is done on the agent's own report: finished, not closed. */
async function finished() {
  rig = makeRig();
  const t = await provenTask(rig, { merge: false });
  await report(t.workerId, "Fixed the login bug. bun test: 12 pass, 0 fail.");
  const done = await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "fixed", citation: "bun test: 12 pass, 0 fail" });
  expect(done.ok).toBe(true);
  expect(t.task().state).toBe("done");
  return t;
}

const prGoal = async (t: { id: string; taskId: string }) => {
  const m = await say("open a pull request into development when it is done");
  return rig.call(t.id, "add_goal", {
    taskId: t.taskId,
    title: "Open the pull request",
    quote: "open a pull request into development",
    userMessageId: m,
    proof: { kind: "pull_request", into: "development" },
    expects: "the https link of the pull request",
  });
};

describe("how a task ends is a goal the user asked for", () => {
  test("a goal added to a done task reopens the same task and the same agent is told", async () => {
    const t = await finished();
    const startedAt = t.task().startedAt;
    const workers = rig.svc.state().workers.length;
    const r = await prGoal(t);
    expect(r.ok).toBe(true);
    expect(rig.svc.state().workers).toHaveLength(workers);
    const task = t.task();
    expect(task.state).toBe("working");
    expect(task.startedAt).toBe(startedAt);
    expect(task.finishedAt).toBeUndefined();
    expect(task.reopenedAfterDone).toBeDefined();
    expect(task.history.some((h) => h.kind === "task_reopened")).toBe(true);
    await until(() => rig.injected.some((l) => l.sessionId === t.workerId && l.text.includes("the https link of the pull request")), "the goal line");
  });

  test("a pull request goal is done on the quoted link, which the task keeps", async () => {
    const t = await finished();
    const added = await prGoal(t);
    const goalId = added.ok ? (added.result as { goalId: string }).goalId : "";
    await report(t.workerId, "Opened https://github.com/acme/app/pull/42 against development.");
    const miss = await rig.call(t.id, "mark_goal_done", { goalId, summary: "opened", citation: "https://github.com/acme/app/pull/43" });
    expect(code(miss)).toBe("CITATION_NOT_FOUND");
    const ok = await rig.call(t.id, "mark_goal_done", { goalId, summary: "opened", citation: "https://github.com/acme/app/pull/42" });
    expect(ok.ok).toBe(true);
    expect(t.task().pr).toMatchObject({ url: "https://github.com/acme/app/pull/42", goalId });
    expect(t.task().state).toBe("done");
    await until(() => events().includes("https://github.com/acme/app/pull/42"), "the pr_opened event");
  });

  test("finishing again does not ask the Lead to re-plan the to-do list a second time", async () => {
    const t = await finished();
    const added = await prGoal(t);
    const goalId = added.ok ? (added.result as { goalId: string }).goalId : "";
    await report(t.workerId, "Opened https://github.com/acme/app/pull/42.");
    const before = rig.injected.filter((l) => l.text.includes("is done")).length;
    await rig.call(t.id, "mark_goal_done", { goalId, summary: "opened", citation: "https://github.com/acme/app/pull/42" });
    await until(() => rig.injected.filter((l) => l.text.includes("is done")).length > before, "the done line");
    const line = rig.injected.filter((l) => l.text.includes("is done")).at(-1)!.text;
    expect(line).not.toContain("todos");
  });

  test("misses never raise the card by themselves: the refusal counts them and the Lead raises it with askUser", async () => {
    const t = await finished();
    const added = await prGoal(t);
    const goalId = added.ok ? (added.result as { goalId: string }).goalId : "";
    await report(t.workerId, "Opened https://github.com/acme/app/pull/98 for review.");
    const call = () => rig.call(t.id, "mark_goal_done", { goalId, summary: "opened", citation: "opened https://github.com/acme/app/pull/99" });
    const first = await call();
    expect(code(first)).toBe("CITATION_NOT_FOUND");
    expect(!first.ok && first.error.message).toContain("Misses on this goal since the agent's last report: 1.");
    expect(!first.ok && first.error.message).toContain("Opened https://github.com/acme/app/pull/98 for review.");
    const second = await call();
    expect(!second.ok && second.error.message).toContain("Misses on this goal since the agent's last report: 2.");
    expect(rig.svc.state().needsYou.some((n) => n.kind === "no_proof")).toBe(false);
    const asked = await rig.call(t.id, "mark_goal_done", { goalId, summary: "opened", askUser: true });
    expect(asked).toMatchObject({ ok: true, result: { asked: true } });
    await rig.call(t.id, "mark_goal_done", { goalId, summary: "opened", askUser: true });
    expect(rig.svc.state().needsYou.filter((n) => n.kind === "no_proof" && n.goalId === goalId && !n.resolvedAt)).toHaveLength(1);
    expect(rig.svc.state().tasks.find((x) => x.id === t.taskId)!.goals.find((g) => g.id === goalId)!.state).not.toBe("done");
  });

  test("a pull request link on plain http proves a pull request goal", async () => {
    const t = await finished();
    const added = await prGoal(t);
    const goalId = added.ok ? (added.result as { goalId: string }).goalId : "";
    await report(t.workerId, "Opened http://git.lan/acme/app/pulls/7.");
    const r = await rig.call(t.id, "mark_goal_done", { goalId, summary: "opened", citation: "http://git.lan/acme/app/pulls/7" });
    expect(r.ok).toBe(true);
  });

  test("a closed task takes no ending", async () => {
    const t = await finished();
    await rig.svc.request({ kind: "close_task", taskId: t.taskId } as never, LOCAL);
    expect(code(await prGoal(t))).not.toBe("ok");
  });
});
