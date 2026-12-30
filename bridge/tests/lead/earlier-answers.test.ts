import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { addAnswer } from "../../src/lead/answers";
import { closeFinishedTask } from "../../src/lead/commands/tasks";
import type { LeadCtx } from "../../src/lead/service";
import { draftTask, git, LOCAL, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const RESEARCH = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;
const keep = (taskId: string, title: string, report: string) =>
  addAnswer(rig.abDir, "p", taskId, { goal: { id: `g-${title}`, title }, report, at: Date.UTC(2026, 11, 28) });
const fileIn = (folder: string, taskId: string) => join(folder, ".antgrid", "handoff", taskId, "earlier-answers.md");
const firstText = () => rig.injected.filter((l) => l.kind === "lead-instruction").map((l) => l.text).at(-1)!;

/** A started task with no agent yet, and answers kept by two tasks the store no longer has. */
async function started(opts: { noBranch?: boolean } = {}) {
  rig = makeRig();
  const id = await openLeadRow(rig);
  keep(RESEARCH, "Find the cause", "The clock drifts.\n\nRuled out: the retry loop.");
  keep(OTHER, "List the callers", "Three callers.");
  const { taskId } = await draftTask(rig, id);
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  if (opts.noBranch) {
    await ctxOf().mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId)!;
      t.noBranch = true;
      delete t.base;
    });
  }
  const start = (earlierTaskIds?: string[]) =>
    rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Fix the drift.", ...(earlierTaskIds ? { earlierTaskIds } : {}) });
  const worker = () => rig.svc.state().workers.at(-1)!;
  return { id, taskId, start, worker };
}

describe("an agent started with earlier tasks", () => {
  test("has their whole reports in a file its first message names, unseen by git", async () => {
    const { taskId, start, worker } = await started();
    const r = await start([RESEARCH, OTHER, RESEARCH]);
    expect(r.ok).toBe(true);
    expect((r as { result: Record<string, unknown> }).result).not.toHaveProperty("note");
    const copy = worker().profile.checkoutPath;
    expect(readFileSync(fileIn(copy, taskId), "utf8")).toBe(
      "# Find the cause\n\nReported 2026-12-28.\n\nThe clock drifts.\n\nRuled out: the retry loop.\n\n# List the callers\n\nReported 2026-12-28.\n\nThree callers.\n",
    );
    expect(git(copy, "status", "--porcelain", "-uall")).toBe("");
    expect(firstText()).toContain(`- .antgrid/handoff/${taskId}/earlier-answers.md in this folder`);
    expect(firstText()).toContain("Fix the drift.");
  });

  test("has the file before it starts", async () => {
    const { taskId, start, worker } = await started();
    let there: boolean | undefined;
    rig.onStart = () => { there = existsSync(fileIn(worker().profile.checkoutPath, taskId)); };
    await start([RESEARCH]);
    expect(there).toBe(true);
  });

  test("without any, is told of no file", async () => {
    const { taskId, start, worker } = await started();
    expect((await start()).ok).toBe(true);
    expect(firstText()).not.toContain("earlier-answers");
    expect(existsSync(fileIn(worker().profile.checkoutPath, taskId))).toBe(false);
  });

  test("a task that kept no report is refused before anything starts", async () => {
    const { taskId, start } = await started();
    const rows = rig.rows.size;
    const r = await start([RESEARCH, taskId]);
    expect(r).toMatchObject({ ok: false, error: { code: "UNKNOWN_TASK" } });
    expect(JSON.stringify(r)).toContain(taskId);
    expect(JSON.stringify(r)).not.toContain(RESEARCH);
    expect(rig.rows.size).toBe(rows);
    expect((await start([RESEARCH])).ok).toBe(true);
  });

  test("a file that cannot be written does not stop the agent, and the orchestrator is told", async () => {
    const { start } = await started();
    const real = rig.sessions.create;
    rig.sessions.create = (name, spec) => {
      const row = real(name, spec);
      for (const rec of rig.records.values()) writeFileSync(join(rec.path, ".antgrid"), "a file, not a folder");
      return row;
    };
    const r = await start([RESEARCH]);
    expect(r.ok).toBe(true);
    expect(JSON.stringify(r)).toContain("it has only your instruction");
    expect(firstText()).not.toContain("earlier-answers");
    expect(firstText()).toContain("Fix the drift.");
  });

  test("a fresh agent on the same task is given them again", async () => {
    const { id, taskId, start, worker } = await started();
    await start([RESEARCH]);
    const old = worker();
    rmSync(fileIn(old.profile.checkoutPath, taskId));
    rig.rows.get(old.sessionId)!.running = false;
    expect((await rig.call(id, "restart_worker", { workerId: old.sessionId, fresh: true })).ok).toBe(true);
    expect(worker().sessionId).not.toBe(old.sessionId);
    expect(readFileSync(fileIn(old.profile.checkoutPath, taskId), "utf8")).toContain("Ruled out: the retry loop.");
    expect(firstText()).toContain("earlier-answers.md in this folder");
  });

  test("in the user's own folder the file is unseen by git, and goes when the task closes", async () => {
    const { taskId, start } = await started({ noBranch: true });
    expect((await start([RESEARCH])).ok).toBe(true);
    expect(existsSync(fileIn(rig.repo, taskId))).toBe(true);
    expect(git(rig.repo, "status", "--porcelain", "-uall")).toBe("");
    await ctxOf().mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId)!;
      t.state = "done";
      t.finishedAt = Date.now();
    });
    await closeFinishedTask(ctxOf(), taskId, "user");
    expect(rig.svc.state().tasks.find((t) => t.id === taskId)?.closedAt).toBeDefined();
    expect(existsSync(fileIn(rig.repo, taskId))).toBe(false);
  });
});
