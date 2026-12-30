import { afterEach, describe, expect, test } from "bun:test";
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { addAnswer, answerPath } from "../../src/lead/answers";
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
const keptAt = (taskId: string) => answerPath(rig.abDir, "p", taskId)!;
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
  const copy = () => worker().profile.checkoutPath;
  return { id, taskId, start, worker, copy };
}

describe("an agent started with earlier tasks", () => {
  test("has their whole reports in a file its first message names, unseen by git", async () => {
    const { taskId, start, copy } = await started();
    const path = keptAt(OTHER);
    writeFileSync(path, JSON.stringify({ ...JSON.parse(readFileSync(path, "utf8")), olderDropped: true }));
    const r = await start([RESEARCH, OTHER, RESEARCH]);
    expect(r.ok).toBe(true);
    expect((r as { result: Record<string, unknown> }).result).not.toHaveProperty("note");
    expect(readFileSync(fileIn(copy(), taskId), "utf8")).toBe(
      "# Find the cause\n\nReported 2026-12-28.\n\nThe clock drifts.\n\nRuled out: the retry loop.\n\n[Older reports of the task below were too long to keep.]\n\n# List the callers\n\nReported 2026-12-28.\n\nThree callers.\n",
    );
    expect(git(copy(), "status", "--porcelain", "-uall")).toBe("");
    expect(firstText()).toContain(`- .antgrid/handoff/${taskId}/earlier-answers.md in this folder`);
    expect(firstText()).toContain("Fix the drift.");
  });

  test("has the file by the time it is recorded, so nothing comes between that and its start", async () => {
    const { taskId, start, copy } = await started();
    const ctx = ctxOf();
    const real = ctx.mutate.bind(ctx);
    let there: boolean | undefined;
    ctx.mutate = async (fn, opts) => {
      const out = await real(fn, opts);
      if (there === undefined && rig.svc.state().workers.length > 0) there = existsSync(fileIn(copy(), taskId));
      return out;
    };
    await start([RESEARCH]);
    expect(there).toBe(true);
  });

  test("a start the task no longer wants leaves no file in the user's own folder", async () => {
    const { taskId, start } = await started({ noBranch: true });
    const real = rig.sessions.create;
    rig.sessions.create = async (name, spec) => {
      const row = await real(name, spec);
      await ctxOf().mutate((d) => { d.tasks.find((x) => x.id === taskId)!.state = "paused"; });
      return row;
    };
    expect(await start([RESEARCH])).toMatchObject({ ok: false, error: { code: "TASK_NOT_ACTIVE" } });
    expect(rig.started).not.toContain("s2");
    expect(existsSync(fileIn(rig.repo, taskId))).toBe(false);
  });

  test("a second start that names none is told of no file, and leaves nothing of the first", async () => {
    const { taskId, start } = await started({ noBranch: true });
    expect((await start([RESEARCH])).ok).toBe(true);
    await ctxOf().mutate((d) => { d.workers = []; });
    expect((await start()).ok).toBe(true);
    expect(rig.svc.state().tasks.find((t) => t.id === taskId)!.earlierTaskIds).toBeUndefined();
    expect(firstText()).not.toContain("earlier-answers");
    expect(existsSync(fileIn(rig.repo, taskId))).toBe(false);
  });

  test("a report that cannot be read is named to the orchestrator, and the others still go along", async () => {
    const { taskId, start, copy } = await started();
    const path = keptAt(OTHER);
    rmSync(path);
    mkdirSync(path);
    const r = await start([RESEARCH, OTHER]);
    expect(r.ok).toBe(true);
    const note = String((r as { result: Record<string, unknown> }).result.note);
    expect(note).toContain(OTHER);
    expect(note).not.toContain(RESEARCH);
    expect(readFileSync(fileIn(copy(), taskId), "utf8")).toContain("The clock drifts.");
  });

  test("a task that kept no report is refused before anything starts", async () => {
    const { taskId, start } = await started();
    const rows = rig.rows.size;
    const r = await start([RESEARCH, taskId]);
    expect(r).toMatchObject({ ok: false, error: { code: "UNKNOWN_TASK" } });
    expect(JSON.stringify(r)).toContain(taskId);
    expect(JSON.stringify(r)).not.toContain(RESEARCH);
    expect(rig.rows.size).toBe(rows);
  });

  test("a fresh agent on the same task is given them again, or the orchestrator is told it was not", async () => {
    const { id, taskId, start, worker, copy } = await started();
    const fresh = () => {
      const old = worker().sessionId;
      rig.rows.get(old)!.running = false;
      return rig.call(id, "restart_worker", { workerId: old, fresh: true });
    };
    await start([RESEARCH]);
    const first = worker().sessionId;
    rmSync(fileIn(copy(), taskId));
    expect((await fresh()).ok).toBe(true);
    expect(worker().sessionId).not.toBe(first);
    expect(readFileSync(fileIn(copy(), taskId), "utf8")).toContain("Ruled out: the retry loop.");
    expect(firstText()).toContain("earlier-answers.md in this folder");

    rmSync(keptAt(RESEARCH));
    const r = await fresh();
    expect(r.ok).toBe(true);
    expect(JSON.stringify(r)).toContain(`The reports of task ${RESEARCH} could not be put`);
    expect(firstText()).not.toContain("earlier-answers");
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
