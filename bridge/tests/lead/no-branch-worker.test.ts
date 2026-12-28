import { afterEach, expect, test } from "bun:test";
import { existsSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { evidenceInboxDir } from "../../src/lead/evidence";
import { LOCAL, draftTask, makeRig, openLeadRow, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

type Spec = { tool?: string; mode?: string; approvalPolicy?: string; isolation?: string; baseBranch?: string; leadWorker?: { taskId: string; branch?: string; checkoutId?: string } };

const mutateOf = (r: Rig) => (r.svc as unknown as { ctx: { mutate(fn: (d: any) => void): Promise<void> } }).ctx.mutate;

/** A started task turned into one with no branch, and fakes that give a branchless lead worker the project folder. */
async function folderTask(over: (t: any) => void = () => {}) {
  rig = makeRig();
  const specs: Spec[] = [];
  const real = rig.sessions.create;
  rig.sessions.create = (name, spec) => {
    specs.push(spec as Spec);
    const lw = (spec as Spec).leadWorker;
    if (lw && lw.branch === undefined) {
      const id = `f${specs.length}`;
      const row = { id, name, tool: spec.tool, leadTaskId: lw.taskId, checkoutId: "main" } as never;
      rig.rows.set(id, row);
      return row;
    }
    return real(name, spec);
  };
  const id = await openLeadRow(rig);
  const { taskId } = await draftTask(rig, id);
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  await mutateOf(rig)((d) => {
    const t = d.tasks.find((x: any) => x.id === taskId);
    t.noBranch = true;
    delete t.base;
    over(t);
  });
  const start = () => rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Reader", instruction: "Look into the bug." });
  return { id, taskId, start, specs };
}

const firstText = () => rig.injected.filter((l) => l.kind === "lead-instruction").map((l) => l.text).at(-1)!;

test("a task with no branch starts its worker shared, in the project folder, with no copy and no branch", async () => {
  const { taskId, start, specs } = await folderTask();
  writeFileSync(join(rig.repo, "users-own-edit.txt"), "x\n");
  const out = await start();
  expect(out.ok).toBe(true);
  const result = (out as { result: Record<string, unknown> }).result;
  expect(result).not.toHaveProperty("branch");
  expect(result.folder).toMatchObject({ commit: expect.any(String), uncommittedFiles: 1, newCopiesStartFrom: expect.any(String) });
  expect(specs.at(-1)).toEqual({ tool: "claude-code", mode: "chat", isolation: "shared", approvalPolicy: "default", leadWorker: { taskId } });
  expect(rig.records.size).toBe(0);
  const w = rig.svc.state().workers[0]!;
  expect(w).toMatchObject({ branch: null, checkoutKind: "project", wantRunning: true });
  expect(w.profile).toEqual({ checkoutPath: rig.repo });
  expect(rig.svc.state().tasks[0]!.busy).toBeUndefined();
});

test("its first message is the project-folder rules, the evidence folder and the goals", async () => {
  const { taskId, start } = await folderTask((t) => { t.goals[0].needsEvidence = true; });
  expect((await start()).ok).toBe(true);
  const text = firstText();
  expect(text).toContain(`the user's own project folder (${rig.repo}), not a copy`);
  expect(text).toContain("Change no files, commit nothing");
  expect(text).not.toContain("Commit your work");
  expect(text).toContain(evidenceInboxDir("p", taskId));
  expect(existsSync(evidenceInboxDir("p", taskId))).toBe(true);
  expect(text).toContain("Name the file(s) that show it by full path in your report.");
  expect(text).toContain("Look into the bug.");
});

test("a linked to-do's issue and the source of its goal words reach the worker", async () => {
  const { start } = await folderTask((t) => {
    t.todos = { source: "user", handPlaced: false, changes: [], link: { url: "https://github.com/a/b/issues/3" } };
    t.goals[0].fromIssue = true;
  });
  expect((await start()).ok).toBe(true);
  const text = firstText();
  expect(text).toContain("Issue: https://github.com/a/b/issues/3. Do not change the issue or the tracker unless a goal asks.");
  expect(text).toContain('From the issue: "fix bug number 1"');
});

test("a turn end of a project worker reports no branch and counts no dirty files", async () => {
  const { start } = await folderTask();
  expect((await start()).ok).toBe(true);
  const workerId = rig.svc.state().workers[0]!.sessionId;
  writeFileSync(join(rig.repo, "users-own-edit.txt"), "x\n");
  const before = rig.injected.length;
  rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "Found it in a.txt.\nNow: done", at: Date.now() });
  await until(() => rig.injected.slice(before).some((l) => l.kind === "lead-report"), "the report");
  const report = rig.injected.slice(before).find((l) => l.kind === "lead-report")!.text;
  expect(report).toContain("It works in the project folder, with no branch of its own.");
  expect(report).not.toContain("uncommitted files");
  expect(report).not.toContain("Branch ");
});

test("restart_worker fresh gives a project worker a new shared session in the same folder", async () => {
  const { taskId, start, specs } = await folderTask();
  expect((await start()).ok).toBe(true);
  const old = rig.svc.state().workers[0]!;
  rig.rows.get(old.sessionId)!.running = false;
  const id = rig.svc.state().lead!.sessionId;
  const out = await rig.call(id, "restart_worker", { workerId: old.sessionId, fresh: true });
  expect(out.ok).toBe(true);
  expect(specs.at(-1)).toMatchObject({ isolation: "shared", leadWorker: { taskId } });
  expect(specs.at(-1)!.leadWorker).not.toHaveProperty("branch");
  const fresh = rig.svc.state().workers.find((w) => w.sessionId !== old.sessionId)!;
  expect(fresh).toMatchObject({ branch: null, checkoutKind: "project" });
  expect(fresh.profile).toEqual({ checkoutPath: rig.repo });
  expect(firstText()).toContain("not a copy");
});

/** A task the Lead made with no branch, started, with its worker running. */
async function madeFolderTask() {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "find why the login test is flaky, change nothing" } as never, LOCAL);
  const msgId = String(said.messageId);
  const made = await rig.call(id, "create_task", {
    title: "Flaky login", short: "Flaky", areas: ["auth"], userMessageIds: [msgId], noBranch: true,
    goals: [{ title: "Find the cause", quote: "why the login test is flaky", userMessageId: msgId, proof: { kind: "report" }, expects: "the cause named" }],
  });
  if (!made.ok) throw new Error(`create_task refused: ${JSON.stringify(made)}`);
  const taskId = String((made.result as { taskId: string }).taskId);
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  const out = await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Reader", instruction: "Look into it." });
  if (!out.ok) throw new Error(`start_worker refused: ${JSON.stringify(out)}`);
  const workerId = rig.svc.state().workers[0]!.sessionId;
  return { id, taskId, workerId };
}

const eventWith = (s: string) => rig.injected.find((l) => l.kind === "lead-event" && l.text.includes(s));

test("the Lead hears that the task works in the project folder, and lines to its worker say so", async () => {
  const { id, workerId } = await madeFolderTask();
  expect(eventWith("works in the project folder, without a branch")).toBeDefined();
  expect(rig.records.size).toBe(0);
  expect(rig.svc.state().workers[0]).toMatchObject({ branch: null, checkoutKind: "project" });
  const sent = await rig.call(id, "send_to_worker", { workerId, text: "check the log too" });
  expect(sent.ok).toBe(true);
  await until(() => rig.injected.some((l) => l.kind === "lead-instruction" && l.text.includes("check the log too")), "the line");
  const line = rig.injected.filter((l) => l.kind === "lead-instruction" && l.text.includes("check the log too")).at(-1)!;
  expect(line.text).toContain("in the project folder, changing nothing");
});

test("a task with no branch that finishes says it changed nothing", async () => {
  const { id, taskId, workerId } = await madeFolderTask();
  rig.svc.onWorkerTurnEnd(workerId, { stopReason: "end_turn", reportTail: "The cause is a shared fixture.\nNow: done", at: Date.now() });
  await until(() => rig.injected.some((l) => l.kind === "lead-report"), "the report");
  const goalId = rig.svc.state().tasks.find((t) => t.id === taskId)!.goals[0]!.id;
  const done = await rig.call(id, "mark_goal_done", { goalId, summary: "Cause found", citation: "The cause is a shared fixture." });
  expect(done.ok).toBe(true);
  await until(() => eventWith("is done.") !== undefined, "the done event");
  expect(eventWith("is done.")!.text).toContain("changed nothing");
  expect(eventWith("is done.")!.text).not.toContain("ask_user");
});
