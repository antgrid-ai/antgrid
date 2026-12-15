import { afterEach, expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { LOCAL, PASSING, commitIn, fakeProofRun, git, makeRig, proofSeams, provenTask, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error!.code);
const events = () => rig.injected.map((l) => l.text).join("\n");

async function rigWith(runner = fakeProofRun(), over: Parameters<typeof makeRig>[0] = {}) {
  rig = makeRig({ ...proofSeams(runner), ...over });
  const t = await provenTask(rig);
  commitIn(t.copy, "work.txt");
  return { runner, ...t };
}

async function proven() {
  const t = await rigWith();
  const started = await rig.call(t.id, "run_proof", { goalId: t.goalId });
  expect(started.ok).toBe(true);
  await until(() => rig.svc.state().evidence.length === 1 && t.task().busy === undefined, "the proof run to finish");
  return t;
}

const ctxOf = () => (rig.svc as unknown as { ctx: { mutate(fn: (d: any) => unknown, o?: unknown): Promise<unknown> } }).ctx;

test("run_proof returns at once and records evidence with a Fresh event", async () => {
  const t = await rigWith();
  const r = await rig.call(t.id, "run_proof", { goalId: t.goalId });
  expect(r.ok && (r.result as { status: string }).status).toBe("started");
  expect(t.task().busy?.op).toBe("run_proof");
  await until(() => t.task().busy === undefined, "the claim to clear");
  const row = rig.svc.state().evidence[0]!;
  expect(row).toMatchObject({ kind: "proof", exitCode: 0, cleanTree: true, command: "bun test", shell: "bash", workerId: t.workerId });
  expect(row.sha).toBe(git(t.copy, "rev-parse", "HEAD"));
  expect(t.task().goals[0]!.evidence).toEqual([{ evidenceId: row.id }]);
  expect(t.task().goals[0]!.proofRun).toBeUndefined();
  await until(() => events().includes("Fresh."), "the proof result event");
  expect(events()).toContain(`bun test exited 0 (evidence ${row.id}) at ${row.sha.slice(0, 7)}. Fresh.`);
});

test("a second run_proof while running returns the same runId", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  const runner = fakeProofRun({ current: async () => (await gate, PASSING) });
  const t = await rigWith(runner);
  const a = await rig.call(t.id, "run_proof", { goalId: t.goalId });
  const b = await rig.call(t.id, "run_proof", { goalId: t.goalId });
  const run = (r: typeof a) => (r.ok ? (r.result as { runId: string }).runId : "");
  expect(run(a)).not.toBe("");
  expect(run(b)).toBe(run(a));
  release();
  await until(() => t.task().busy === undefined, "the run to finish");
  expect(runner.calls).toHaveLength(1);
});

test("run_proof on another goal of a busy task is TASK_BUSY", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  const t = await rigWith(fakeProofRun({ current: async () => (await gate, PASSING) }));
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await ctxOf().mutate((d) => {
    const task = d.tasks[0];
    task.goals.push({ ...task.goals[0], id: "g-second", ref: "B", proofRun: undefined });
  });
  const other = await rig.call(t.id, "run_proof", { goalId: "g-second" });
  expect(code(other as never)).toBe("PROOF_MISSING");
  await ctxOf().mutate((d) => {
    d.workers[0].goalIds.push("g-second");
  });
  expect(code((await rig.call(t.id, "run_proof", { goalId: "g-second" })) as never)).toBe("TASK_BUSY");
  release();
  await until(() => t.task().busy === undefined, "the run to finish");
});

test("run_proof persists goal.proofRun durably and clears it at commit", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  const t = await rigWith(fakeProofRun({ current: async () => (await gate, PASSING) }));
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  const onDisk = JSON.parse(readFileSync(join(rig.abDir, "agents", "p", "lead.json"), "utf8"));
  expect(onDisk.tasks[0].goals[0].proofRun.runId).toBe(t.task().busy!.attemptId);
  release();
  await until(() => t.task().goals[0]!.proofRun === undefined, "the commit");
});

test("mark_goal_done refuses PROOF_STALE after a later commit and accepts fresh proof", async () => {
  const t = await proven();
  commitIn(t.copy, "later.txt");
  const stale = await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" });
  expect(code(stale as never)).toBe("PROOF_STALE");
  expect(t.task().goals[0]!.state).not.toBe("done");

  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => rig.svc.state().evidence.length === 2 && t.task().busy === undefined, "the second run");
  const ok = await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" });
  expect(ok.ok).toBe(true);
  expect(t.task().goals[0]!.proofLine).toContain("bun test");
  expect(t.task().goals[0]!.proofLine).toContain(git(t.copy, "rev-parse", "HEAD").slice(0, 7));
});

test("a later commit reopens a done commands goal at the next turn-end", async () => {
  const t = await proven();
  expect((await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" })).ok).toBe(true);
  const sha = commitIn(t.copy, "later.txt");
  rig.svc.onWorkerTurnEnd(t.workerId, { at: Date.now(), reportTail: "did more" } as never);
  await until(() => t.task().goals[0]!.state === "open", "the goal to reopen");
  expect(t.task().history.some((h) => h.kind === "proof_stale")).toBe(true);
  await until(() => events().includes("is no longer proven"), "the stale event");
  expect(events()).toContain(`moved to ${sha.slice(0, 7)}`);
  expect(t.task().goals[0]!.doneAt).toBeUndefined();
});

test("no staleness after merge", async () => {
  const t = await proven();
  expect((await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" })).ok).toBe(true);
  await ctxOf().mutate((d) => {
    d.tasks[0].integration = { ...d.tasks[0].integration, state: "merged", finalCheck: "running" };
  });
  commitIn(t.copy, "after.txt");
  rig.svc.onWorkerTurnEnd(t.workerId, { at: Date.now(), reportTail: "more" } as never);
  await new Promise((r) => setTimeout(r, 100));
  expect(t.task().goals[0]!.state).toBe("done");
});

test("get_state reports evidenceFresh without changing goal state", async () => {
  const t = await proven();
  expect((await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" })).ok).toBe(true);
  const fresh = async () => {
    const r = await rig.call(t.id, "get_state");
    return r.ok ? (r.result as any).tasks[0].goals[0].evidenceFresh : undefined;
  };
  expect(await fresh()).toBe(true);
  commitIn(t.copy, "later.txt");
  expect(await fresh()).toBe(false);
  expect(t.task().goals[0]!.state).toBe("done");
});

test("second PROOF_MISSING at the same tip raises no_proof", async () => {
  const t = await rigWith();
  const done = () => rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" });
  const first = await done();
  expect(code(first as never)).toBe("PROOF_MISSING");
  expect(first.ok === false && first.error.message).toContain('no passing, clean proof for "bun test"');
  expect(rig.svc.state().needsYou.filter((n) => n.kind === "no_proof")).toHaveLength(0);
  await done();
  expect(rig.svc.state().needsYou.filter((n) => n.kind === "no_proof")).toHaveLength(1);
});

test("a failing proof is not counted", async () => {
  const t = await rigWith(fakeProofRun({ current: { exitCode: 1, tail: "1 fail" } }));
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => rig.svc.state().evidence.length === 1 && t.task().busy === undefined, "the run");
  expect(code((await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "x" })) as never)).toBe("PROOF_MISSING");
  await until(() => events().includes("Not counted"), "the event");
});

test("merge goal cannot be marked done by the lead", async () => {
  const t = await rigWith();
  const r = await rig.call(t.id, "mark_goal_done", { goalId: t.mergeGoalId, summary: "x" });
  expect(code(r as never)).toBe("MERGE_GOAL_BRIDGE_OWNED");
});

test("reopen_goal clears the integration and requeues the task", async () => {
  const t = await proven();
  await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" });
  await ctxOf().mutate((d) => {
    const task = d.tasks[0];
    task.state = "done";
    task.finishedAt = 5;
    task.goals.forEach((g: any) => (g.state = "done"));
    task.integration = { ...task.integration, state: "merged", mergedSha: "a".repeat(40), finalCheck: "failed" };
    task.finalCheck = [{ evidenceId: "x" }];
    d.needsYou.push({ id: "ny1", taskId: task.id, kind: "base_blocked", since: 1, detail: { reason: "final_check_failed" } });
  });
  await rig.svc.request({ kind: "reopen_goal", goalId: t.goalId } as never, LOCAL);
  const task = t.task();
  expect(task.integration).toEqual({ base: "development", state: "pending" });
  expect(task.finalCheck).toBeUndefined();
  expect(task.finishedAt).toBeUndefined();
  expect(["queued", "working"]).toContain(task.state);
  expect(task.goals.find((g) => g.proof.kind === "merge")!.state).toBe("open");
  expect(rig.svc.state().needsYou.find((n) => n.id === "ny1")!.resolvedAt).toBeDefined();
});

test("get_evidence returns the row with its output tail; unknown id is INVALID_ARGUMENT", async () => {
  const t = await proven();
  const row = rig.svc.state().evidence[0]!;
  const got = await rig.svc.request({ kind: "get_evidence", evidenceId: row.id } as never, LOCAL);
  expect(got).toMatchObject({ id: row.id, outputTail: PASSING.tail });
  await expect(rig.svc.request({ kind: "get_evidence", evidenceId: "nope" } as never, LOCAL)).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
  void t;
});

test("a finished task's goals are left alone when its branch moves", async () => {
  const t = await proven();
  expect((await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" })).ok).toBe(true);
  await ctxOf().mutate((d) => {
    d.tasks[0].state = "cancelled";
  });
  const before = JSON.stringify(t.task().goals);
  commitIn(t.copy, "late.txt");
  rig.svc.onWorkerTurnEnd(t.workerId, { at: Date.now(), reportTail: "more" } as never);
  await new Promise((r) => setTimeout(r, 150));
  expect(JSON.stringify(t.task().goals)).toBe(before);
  expect(t.task().history.some((h) => h.kind === "proof_stale")).toBe(false);
  expect(events()).not.toContain("is no longer proven");
});

test("a newer failing proof at the tip reopens a done goal at the next turn-end", async () => {
  const runner = fakeProofRun();
  rig = makeRig({ ...proofSeams(runner) });
  const t = await provenTask(rig);
  commitIn(t.copy, "work.txt");
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => rig.svc.state().evidence.length === 1 && t.task().busy === undefined, "the first run");
  expect((await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" })).ok).toBe(true);

  commitIn(t.copy, "later.txt");
  runner.answer.current = { exitCode: 1, tail: "1 fail" };
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => rig.svc.state().evidence.length === 2 && t.task().busy === undefined, "the failing run");
  rig.svc.onWorkerTurnEnd(t.workerId, { at: Date.now(), reportTail: "more" } as never);
  await until(() => t.task().goals[0]!.state === "open", "the goal to reopen");
  expect(t.task().history.some((h) => h.kind === "proof_stale")).toBe(true);
});
