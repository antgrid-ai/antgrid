import { afterEach, expect, test } from "bun:test";
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { LeadService } from "../../src/lead/service";
import { PASSING, commitIn, fakeProofRun, git, makeRig, proofSeams, provenTask, restartedService, stopEverything, until, type Again, type Rig } from "./support";

let rig: Rig;
let extras: LeadService[] = [];
afterEach(() => {
  for (const s of extras) s.dispose();
  extras = [];
  rig?.cleanup();
});

const ctxOf = (svc: LeadService) => (svc as unknown as { ctx: { mutate(fn: (d: any) => unknown, o?: unknown): Promise<unknown>; proof: { children: { track(p: unknown): () => void; liveCount(): number } } } }).ctx;
const needs = (svc: LeadService, kind: string) => svc.state().needsYou.filter((n) => n.kind === kind && n.resolvedAt === undefined);

async function proven(gate?: Promise<void>) {
  const runner = fakeProofRun();
  rig = makeRig(proofSeams(runner));
  const t = await provenTask(rig);
  commitIn(t.copy, "work.txt");
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => t.task().busy === undefined && rig.svc.state().evidence.length === 1, "the proof");
  await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "done" });
  if (gate) runner.answer.current = async () => (await gate, PASSING);
  return { runner, ...t };
}

function again(t: { runner: ReturnType<typeof fakeProofRun> }): Again {
  stopEverything(rig);
  return restartedService(rig, proofSeams(t.runner), extras);
}

const running = (t: Awaited<ReturnType<typeof proven>>, extra: object = {}) =>
  ctxOf(rig.svc).mutate((d) => {
    const task = d.tasks[0];
    task.busy = { op: "integrate", attemptId: "a1", since: 1 };
    task.integration = {
      base: "development", state: "running", attemptId: "a1", startedAt: 1,
      expectedBaseSha: git(rig.repo, "rev-parse", "HEAD"), branchSha: git(t.copy, "rev-parse", "HEAD"), ...extra,
    };
  }, { durable: true });

test("a running merge that landed is recorded as merged and its final check runs", async () => {
  const t = await proven();
  await running(t);
  git(rig.repo, "merge", "--ff-only", "-q", t.branch);
  const a = again(t);
  await a.svc.start();
  await until(() => a.svc.state().tasks[0]!.state === "done", "the recovered final check");
  const task = a.svc.state().tasks[0]!;
  expect(task.integration).toMatchObject({ state: "merged", finalCheck: "passed", mergedSha: git(t.copy, "rev-parse", "HEAD") });
  expect(task.history.some((h) => h.kind === "integrated")).toBe(true);
  expect(task.busy).toBeUndefined();
});

test("a running merge that did not land asks the user", async () => {
  const t = await proven();
  await running(t);
  const a = again(t);
  await a.svc.start();
  const task = a.svc.state().tasks[0]!;
  expect(task.integration).toMatchObject({ state: "refused", refusedCode: "INTERRUPTED" });
  expect(needs(a.svc, "base_blocked")[0]!.detail).toEqual({ reason: "INTERRUPTED" });
  expect(task.history.some((h) => h.kind === "integrate_interrupted")).toBe(true);
  expect(task.busy).toBeUndefined();
});

test("a merged task whose final check was running runs it again", async () => {
  const t = await proven();
  git(rig.repo, "merge", "--ff-only", "-q", t.branch);
  await ctxOf(rig.svc).mutate((d) => {
    d.tasks[0].busy = { op: "final_check", attemptId: "f1", since: 1 };
    d.tasks[0].integration = {
      base: "development", state: "merged", mergedSha: git(t.copy, "rev-parse", "HEAD"), mode: "ff_in_folder",
      preMergeBaseSha: git(rig.repo, "rev-parse", "HEAD~1"), at: 1, finalCheck: "running",
    };
  }, { durable: true });
  const a = again(t);
  await a.svc.start();
  await until(() => a.svc.state().tasks[0]!.state === "done", "the final check");
  expect(a.svc.state().tasks[0]!.integration!.finalCheck).toBe("passed");
});

test("start clears an interrupted proof run and says so", async () => {
  const t = await proven();
  await ctxOf(rig.svc).mutate((d) => {
    d.tasks[0].busy = { op: "run_proof", attemptId: "r1", since: 1 };
    d.tasks[0].goals[0].proofRun = { runId: "r1", startedAt: 1 };
  }, { durable: true });
  const a = again(t);
  await a.svc.start();
  const task = a.svc.state().tasks[0]!;
  expect(task.goals[0]!.proofRun).toBeUndefined();
  expect(task.busy).toBeUndefined();
  expect(task.history.some((h) => h.kind === "proof_interrupted")).toBe(true);
  expect(a.injected.map((l) => l.text).join("\n")).toContain("Fix it");
});

test("beginShutdown and dispose leave claims and running records on disk", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  const t = await proven(gate);
  commitIn(t.copy, "again.txt");
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => t.runner.calls.length === 2, "the second run to start");
  rig.svc.beginShutdown();
  rig.svc.dispose();
  release();
  await new Promise((r) => setTimeout(r, 150));
  const onDisk = JSON.parse(readFileSync(join(rig.abDir, "agents", "p", "lead.json"), "utf8")).tasks[0];
  expect(onDisk.busy.op).toBe("run_proof");
  expect(onDisk.goals[0].proofRun).toBeDefined();
});

test("dispose kills tracked proof children", async () => {
  const t = await proven();
  const child = spawn(process.execPath, ["-e", "setTimeout(() => {}, 60000)"], { stdio: "ignore", detached: process.platform !== "win32" });
  const untrack = ctxOf(rig.svc).proof.children.track(child);
  expect(ctxOf(rig.svc).proof.children.liveCount()).toBe(1);
  let exited = false;
  child.on("exit", () => (exited = true));
  rig.svc.dispose();
  await until(() => exited, "the child to die", 8000);
  untrack();
  void t;
});

test("keepsWarm holds for a proof run, a merge and a final check", async () => {
  let release!: () => void;
  const gate = new Promise<void>((r) => (release = r));
  const t = await proven(gate);
  commitIn(t.copy, "again.txt");
  await rig.call(t.id, "run_proof", { goalId: t.goalId });
  await until(() => t.runner.calls.length === 2, "the run to start");
  expect(rig.svc.state().tasks[0]!.goals[0]!.proofRun).toBeDefined();
  expect(rig.svc.keepsWarm()).toBe(true);
  release();
  await until(() => t.task().busy === undefined, "the run to finish");

  stopEverything(rig);
  await ctxOf(rig.svc).mutate((d) => (d.tasks[0].state = "paused"));
  expect(rig.svc.keepsWarm()).toBe(false);
  for (const op of ["integrate", "final_check"]) {
    await ctxOf(rig.svc).mutate((d) => {
      d.tasks[0].state = "paused";
      d.tasks[0].busy = { op, attemptId: "x", since: 1 };
    });
    expect(rig.svc.keepsWarm()).toBe(true);
    await ctxOf(rig.svc).mutate((d) => delete d.tasks[0].busy);
  }
  await ctxOf(rig.svc).mutate((d) => {
    d.tasks[0].integration = { base: "development", state: "running", attemptId: "x", startedAt: 1 };
  });
  expect(rig.svc.keepsWarm()).toBe(true);
});

test("recovered final checks claim only after start has cleared every busy", async () => {
  const t = await proven();
  git(rig.repo, "merge", "--ff-only", "-q", t.branch);
  await ctxOf(rig.svc).mutate((d) => {
    d.tasks[0].busy = { op: "final_check", attemptId: "f1", since: 1 };
    d.tasks[0].integration = {
      base: "development", state: "merged", mergedSha: git(t.copy, "rev-parse", "HEAD"), mode: "ff_in_folder",
      preMergeBaseSha: git(rig.repo, "rev-parse", "HEAD~1"), at: 1, finalCheck: "running",
    };
  }, { durable: true });
  const a = again(t);
  await a.svc.start();
  const task = () => a.svc.state().tasks[0]!;
  // A claim still carrying the stale attempt id would mean the new check was
  // claimed before the clearing pass ran and then wiped.
  expect(task().busy?.attemptId).not.toBe("f1");
  await until(() => task().state === "done", "the final check");
});
