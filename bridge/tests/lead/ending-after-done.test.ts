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

  describe("the card for a goal with no proof", () => {
    async function asked(blocker?: string) {
      const t = await finished();
      const added = await prGoal(t);
      const goalId = added.ok ? (added.result as { goalId: string }).goalId : "";
      const ask = (b?: string) => rig.call(t.id, "mark_goal_done", { goalId, summary: "opened", askUser: true, ...(b ? { blocker: b } : {}) });
      expect(await ask(blocker)).toMatchObject({ ok: true, result: { asked: true } });
      const cards = () => rig.svc.state().needsYou.filter((n) => n.kind === "no_proof" && n.goalId === goalId);
      const goal = () => t.task().goals.find((g) => g.id === goalId)!;
      const accept = () => rig.svc.request({ kind: "answer_needs_you", needsYouId: cards()[0]!.id, choice: "mark_done_anyway" } as never, LOCAL);
      return { ...t, goalId, ask, cards, goal, accept };
    }

    test("askUser alone raises it at once; a later blocker lands on the same card and reaches the app", async () => {
      const t = await asked();
      expect(t.cards()).toHaveLength(1);
      expect(t.cards()[0]!.detail).toBeUndefined();
      const onWire = () => rig.svc.wire().needsYou.find((n) => n.id === t.cards()[0]!.id)?.detail;
      await t.ask("The base branch does not build.");
      expect(onWire()).toEqual({ blocker: "The base branch does not build." });
      await t.ask("The remote refuses the sign-in.");
      expect(onWire()).toEqual({ blocker: "The remote refuses the sign-in." });
      await t.ask();
      expect(onWire()).toEqual({ blocker: "The remote refuses the sign-in." });
      expect(t.cards()).toHaveLength(1);
    });

    test("a blocker on the first ask is on the card, and one without askUser is ignored", async () => {
      const t = await asked("The host is down.");
      expect(t.cards()[0]!.detail).toEqual({ blocker: "The host is down." });
      await report(t.workerId, "Opened https://github.com/acme/app/pull/42.");
      const r = await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "opened", citation: "https://github.com/acme/app/pull/42", blocker: "stale" });
      expect(r.ok).toBe(true);
      expect(t.cards()).toHaveLength(1);
      expect(t.cards()[0]!.detail).toEqual({ blocker: "The host is down." });
    });

    const settled = async (t: Awaited<ReturnType<typeof asked>>, state: "done" | "dropped") => {
      expect(t.cards()[0]!.resolvedAt).toBeDefined();
      await expect(t.accept()).rejects.toMatchObject({ code: "ALREADY_ANSWERED" });
      expect(t.goal().state).toBe(state);
      expect(t.goal().waived).toBeUndefined();
    };

    test("proving the goal closes it, and a late Accept waives nothing", async () => {
      const t = await asked("The host is down.");
      await report(t.workerId, "Opened https://github.com/acme/app/pull/42.");
      expect((await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "opened", citation: "https://github.com/acme/app/pull/42" })).ok).toBe(true);
      await settled(t, "done");
    });

    test("dropping the goal closes it, and a late Accept waives nothing", async () => {
      const t = await asked();
      expect((await rig.call(t.id, "change_task", { taskId: t.taskId, op: "drop_goal", goalId: t.goalId })).ok).toBe(true);
      await settled(t, "dropped");
    });

    test("asking about a goal the user drops at the same moment leaves no card open", async () => {
      const t = await finished();
      const added = await prGoal(t);
      const goalId = added.ok ? (added.result as { goalId: string }).goalId : "";
      const drop = rig.svc.request({ kind: "drop_goal", goalId } as never, LOCAL);
      const ask = rig.call(t.id, "mark_goal_done", { goalId, summary: "opened", askUser: true });
      await drop;
      expect(code(await ask)).toBe("GOAL_FINISHED");
      expect(rig.svc.state().needsYou.some((n) => n.kind === "no_proof" && n.resolvedAt === undefined)).toBe(false);
    });

    test("replacing the goal closes it, and a late Accept waives nothing", async () => {
      const t = await asked();
      const m = await say("push the branch instead");
      const r = await rig.call(t.id, "replace_goal", {
        goalId: t.goalId, title: "Push", quote: "push the branch", userMessageId: m, proof: { kind: "report" }, expects: "the pushed commit",
      });
      expect(r.ok).toBe(true);
      await settled(t, "dropped");
    });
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
