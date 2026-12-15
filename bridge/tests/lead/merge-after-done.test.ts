import { afterEach, describe, expect, test } from "bun:test";
import { commitIn, fakeProofRun, git, LOCAL, makeRig, proofSeams, provenTask, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);
const ctxOf = () => (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => unknown, o?: unknown): Promise<unknown> } }).ctx;
const events = () => rig.injected.map((l) => l.text).join("\n");

async function say(text: string): Promise<string> {
  const r = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  return String(r.messageId);
}

/** A task that finished without a merge goal: done, integration pending, one worker with a commit. */
async function doneUnmerged() {
  rig = makeRig({ ...proofSeams(fakeProofRun()) });
  const t = await provenTask(rig, { merge: false });
  commitIn(t.copy, "work.txt");
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => rig.svc.state().evidence.length >= 1 && t.task().busy === undefined, "the proof run");
  const done = await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" });
  expect(done.ok).toBe(true);
  expect(t.task().state).toBe("done");
  return t;
}

const mergeGoal = async (t: { id: string; taskId: string }, quote = "merge it into development", said = `Yes, ${quote}.`) => {
  const m = await say(said);
  return rig.call(t.id, "add_goal", { taskId: t.taskId, title: "Merge it", quote, userMessageId: m, proof: { kind: "merge" } });
};
const result = <T,>(r: { ok: boolean; result?: unknown }) => (r.ok ? (r.result as T) : (undefined as never));

describe("add_goal merge goal on a done task", () => {
  test("reopens the same task, then integrate merges with the same agent", async () => {
    const t = await doneUnmerged();
    const startedAt = t.task().startedAt;
    const workersBefore = rig.svc.state().workers.length;
    const tasksBefore = rig.svc.state().tasks.length;
    await ctxOf().mutate((d) => (d.backlog.replanPending = undefined));

    const r = await mergeGoal(t);
    expect(r.ok).toBe(true);
    const out = result<{ reopened: boolean; base: string; branches: { containsBase: boolean; ahead: number }[] }>(r);
    expect(out.reopened).toBe(true);
    expect(out.base).toBe("development");
    expect(out.branches[0]).toMatchObject({ containsBase: true });
    expect(out.branches[0]!.ahead).toBeGreaterThan(0);
    const task = t.task();
    expect(task.state).toBe("working");
    expect(task.startedAt).toBe(startedAt);
    expect(task.finishedAt).toBeUndefined();
    expect(task.mergeAfterDone).toBeDefined();
    expect(task.integration).toEqual({ base: "development", state: "pending" });
    expect(task.now?.text).toBe("Merging into development");
    expect(task.history.some((h) => h.kind === "task_reopened")).toBe(true);

    const merged = await rig.call(t.id, "integrate", { taskId: t.taskId, workerId: t.workerId });
    expect(merged.ok).toBe(true);
    await until(() => t.task().state === "done", "the final check and done", 20_000);
    expect(t.task().integration?.state).toBe("merged");
    expect(t.task().goals.find((g) => g.proof.kind === "merge")!.state).toBe("done");
    expect(git(rig.repo, "rev-parse", "development")).toBe(git(t.copy, "rev-parse", "HEAD"));
    expect(rig.svc.state().workers).toHaveLength(workersBefore);
    expect(rig.svc.state().tasks).toHaveLength(tasksBefore);
    expect(rig.svc.state().backlog.replanPending).toBeUndefined();
    expect(rig.svc.state().needsYou.filter((n) => n.resolvedAt === undefined)).toHaveLength(0);
  });

  test("a moved base: integrate refuses, the agent merges it in, the proof reruns, then it merges", async () => {
    const t = await doneUnmerged();
    commitIn(rig.repo, "base-only.txt");
    const r = await mergeGoal(t);
    expect(result<{ branches: { containsBase: boolean }[] }>(r).branches[0]!.containsBase).toBe(false);
    expect(code(await rig.call(t.id, "integrate", { taskId: t.taskId, workerId: t.workerId }))).toBe("BRANCH_BEHIND_BASE");

    git(t.copy, "-c", "user.email=t@e.com", "-c", "user.name=t", "merge", "--no-edit", "development");
    expect(code(await rig.call(t.id, "integrate", { taskId: t.taskId, workerId: t.workerId }))).toBe("GOALS_OPEN");
    await rig.call(t.id, "run_proof", { goalId: t.goalId });
    await until(() => t.task().busy === undefined, "the proof run");
    expect((await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "again" })).ok).toBe(true);
    expect(t.task().state).toBe("working");
    expect((await rig.call(t.id, "integrate", { taskId: t.taskId, workerId: t.workerId })).ok).toBe(true);
    await until(() => t.task().state === "done", "done again", 20_000);
  });

  test("dropping the merge goal puts the task back to done without a replan", async () => {
    const t = await doneUnmerged();
    const r = await mergeGoal(t);
    const goalId = result<{ goalId: string }>(r).goalId;
    await ctxOf().mutate((d) => (d.backlog.replanPending = undefined));
    await rig.svc.request({ kind: "drop_goal", goalId } as never, LOCAL);
    expect(t.task().state).toBe("done");
    expect(rig.svc.state().backlog.replanPending).toBeUndefined();
  });

  test("refuses what is not a merge after done", async () => {
    const t = await doneUnmerged();
    const m = await say("also write the docs");
    const other = await rig.call(t.id, "add_goal", { taskId: t.taskId, title: "Docs", quote: "write the docs", userMessageId: m, proof: { kind: "report" } });
    expect(code(other)).toBe("TASK_FINISHED");
    expect(!other.ok && other.error.message).toContain("Only a merge goal can be added");

    expect(code(await mergeGoal(t, "nothing like that", "Yes, merge it into development."))).toBe("QUOTE_NOT_FOUND");

    expect((await mergeGoal(t)).ok).toBe(true);
    expect(code(await mergeGoal(t))).toBe("INVALID_ARGUMENT");
  });

  test("refuses research, publish, no base, a deleted base, no commits ahead, a published landing and a busy task", async () => {
    const t = await doneUnmerged();
    const set = (fn: (task: any, d: any) => void) => ctxOf().mutate((d) => fn(d.tasks[0], d));
    const expectRefusal = async (expected: string, setup: (task: any, d: any) => void, undo: (task: any, d: any) => void) => {
      await set(setup);
      expect(code(await mergeGoal(t))).toBe(expected);
      await set(undo);
    };
    await expectRefusal("RESEARCH_TASK", (x) => (x.research = true), (x) => delete x.research);
    await expectRefusal("PUBLISH_TASK", (x) => (x.publishes = "l1"), (x) => delete x.publishes);
    await expectRefusal("TASK_BUSY", (x) => (x.busy = { op: "close_task", attemptId: "a", since: 1 }), (x) => delete x.busy);
    const base = t.task().integration;
    await expectRefusal("BASE_REQUIRED", (x) => { delete x.integration; delete x.base; }, (x) => (x.integration = base));
    await expectRefusal("BASE_NOT_FOUND", (x) => (x.integration = { base: "gone-branch", state: "pending" }), (x) => (x.integration = base));
    await expectRefusal("NOTHING_TO_MERGE", (x) => (x.integration = { base: "development", state: "merged", mergedSha: "x" }), (x) => (x.integration = base));
    git(rig.repo, "branch", "same-as-work", t.branch);
    await expectRefusal("NOTHING_TO_MERGE", (x) => (x.integration = { base: "same-as-work", state: "pending" }), (x) => (x.integration = base));
    await set((x, d) => {
      d.landings.push({ id: "l2", branch: "feat", from: "development", state: "published", proposedAt: 1 });
      x.base = { branch: "development", by: "default", landingId: "l2", at: 1 };
    });
    expect(code(await mergeGoal(t))).toBe("LANDING_PUBLISHED");
  });

  test("a closed task stays unknown and says it is closed", async () => {
    const t = await doneUnmerged();
    await ctxOf().mutate((d) => (d.tasks[0].closedAt = 5));
    const r = await mergeGoal(t);
    expect(code(r)).toBe("UNKNOWN_TASK");
    expect(!r.ok && r.error.message).toContain("is closed");
  });

  test("the task changing while git ran is TASK_BUSY", async () => {
    rig = makeRig({ ...proofSeams(fakeProofRun()) });
    const t = await provenTask(rig, { merge: false });
    commitIn(t.copy, "work.txt");
    await rig.call(t.id, "run_proof", { goalId: t.goalId });
    await until(() => t.task().busy === undefined, "the proof run");
    await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" });
    const m = await say("merge it into development");
    let flipped = false;
    const orig = (rig.svc as any).ctx.git;
    (rig.svc as any).ctx.git = async (cwd: string, args: string[]) => {
      if (!flipped && args[0] === "rev-list") {
        flipped = true;
        await ctxOf().mutate((d) => (d.tasks[0].busy = { op: "close_task", attemptId: "a", since: 1 }));
      }
      return orig(cwd, args);
    };
    const r = await rig.call(t.id, "add_goal", { taskId: t.taskId, title: "Merge", quote: "merge it into development", userMessageId: m, proof: { kind: "merge" } });
    expect(code(r)).toBe("TASK_BUSY");
  });
});

describe("merge_done_task", () => {
  test("one branch that contains the base merges at once as the user, with no new agent", async () => {
    const t = await doneUnmerged();
    const before = rig.injected.length;
    const out = await rig.svc.request({ kind: "merge_done_task", taskId: t.taskId } as never, LOCAL);
    expect(out.merging).toBe(true);
    const goal = t.task().goals.find((g) => g.proof.kind === "merge")!;
    const source = rig.svc.state().userMessages.find((m) => m.id === goal.sourceMessageId)!;
    expect(source.via).toBe("add_goal");
    await until(() => t.task().state === "done" && t.task().integration?.state === "merged", "the merge", 20_000);
    expect(git(rig.repo, "rev-parse", "development")).toBe(git(t.copy, "rev-parse", "HEAD"));
    expect(rig.svc.state().workers).toHaveLength(1);
    expect(events().slice(0)).not.toContain("asked to merge");
    void before;
  });

  test("a moved base tells the Lead instead", async () => {
    const t = await doneUnmerged();
    commitIn(rig.repo, "base-only.txt");
    const out = await rig.svc.request({ kind: "merge_done_task", taskId: t.taskId } as never, LOCAL);
    expect(out.merging).toBe(false);
    expect(t.task().state).toBe("working");
    expect(events()).toContain('The user asked to merge task "Fix login" into development');
    expect(events()).toContain("merge development in");
  });

  test("is refused for tasks that are not done, closed, research or publishing", async () => {
    const t = await doneUnmerged();
    const call = (id = t.taskId) => rig.svc.request({ kind: "merge_done_task", taskId: id } as never, LOCAL).then(() => "ok", (e: { code: string }) => e.code);
    await ctxOf().mutate((d) => (d.tasks[0].research = true));
    expect(await call()).toBe("RESEARCH_TASK");
    await ctxOf().mutate((d) => { delete d.tasks[0].research; d.tasks[0].publishes = "l1"; });
    expect(await call()).toBe("PUBLISH_TASK");
    await ctxOf().mutate((d) => { delete d.tasks[0].publishes; d.tasks[0].closedAt = 9; });
    expect(await call()).toBe("UNKNOWN_TASK");
    await ctxOf().mutate((d) => { delete d.tasks[0].closedAt; d.tasks[0].state = "working"; });
    expect(await call()).toBe("TASK_NOT_FINISHED");
  });

  test("a task with nothing ahead of the base records itself merged when the merge is refused", async () => {
    const t = await doneUnmerged();
    const view = () => ({
      wire: (rig.svc.wire() as any).tasks.find((x: any) => x.id === t.taskId).unmerged,
      header: (rig.svc.state() as any).tasks.find((x: any) => x.id === t.taskId).integration,
    });
    git(rig.repo, "branch", "same-as-work", t.branch);
    await ctxOf().mutate((d) => (d.tasks[0].integration = { base: "same-as-work", state: "pending" }));
    expect(view().wire).toBe(true);
    const refused = await rig.svc.request({ kind: "merge_done_task", taskId: t.taskId } as never, LOCAL).then(() => "ok", (e: { code: string }) => e.code);
    expect(refused).toBe("NOTHING_TO_MERGE");
    expect(view().wire).toBeUndefined();
    expect(view().header.state).toBe("merged");
  });

  test("a task whose pull request is open is not offered the merge", async () => {
    const t = await doneUnmerged();
    const wire = () => (rig.svc.wire() as any).tasks.find((x: any) => x.id === t.taskId);
    expect(wire().unmerged).toBe(true);
    await ctxOf().mutate((d) => {
      d.landings.push({ id: "l9", branch: "feat", from: "development", state: "publishing", proposedAt: 1 });
      d.tasks[0].base = { branch: "development", by: "default", landingId: "l9", at: 1 };
    });
    expect(wire().unmerged).toBeUndefined();
  });

  test("a closed Lead refuses a merge that would need it, before the task is reopened", async () => {
    const t = await doneUnmerged();
    commitIn(rig.repo, "base-only.txt");
    await ctxOf().mutate((d) => (d.lead.status = "closed"));
    const out = await rig.svc.request({ kind: "merge_done_task", taskId: t.taskId } as never, LOCAL).then(() => "ok", (e: { code: string }) => e.code);
    expect(out).toBe("LEAD_NOT_OPEN");
    expect(t.task().state).toBe("done");
    expect(t.task().goals.some((g) => g.proof.kind === "merge")).toBe(false);
  });

  test("the wire marks a done task unmerged and drops the mark once it merges", async () => {
    const t = await doneUnmerged();
    expect(t.task().state).toBe("done");
    const wire = () => (rig.svc.wire() as any).tasks.find((x: any) => x.id === t.taskId);
    expect(wire().unmerged).toBe(true);
    await rig.svc.request({ kind: "merge_done_task", taskId: t.taskId } as never, LOCAL);
    await until(() => t.task().state === "done" && t.task().integration?.state === "merged", "the merge", 20_000);
    expect(wire().unmerged).toBeUndefined();
  });
});
