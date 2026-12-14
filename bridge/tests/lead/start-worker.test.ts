import { afterEach, expect, test } from "bun:test";
import { LOCAL, draftTask, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

async function startedTask() {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const { taskId } = await draftTask(rig, id);
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  const goalId = rig.svc.state().tasks[0]!.goals[0]!.id;
  const start = () =>
    rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
  return { id, taskId, start };
}

const mutateOf = (r: Rig) => (r.svc as unknown as { ctx: { mutate(fn: (d: any) => void): Promise<void> } }).ctx.mutate;

test("start_worker records the claim before the session exists and the worker only once it does", async () => {
  const { taskId, start } = await startedTask();
  const real = rig.sessions.create;
  let seen: { busy: string | undefined; workers: number } | undefined;
  rig.sessions.create = (name, spec) => {
    const t = rig.svc.state().tasks.find((x) => x.id === taskId)!;
    seen = { busy: t.busy?.op, workers: rig.svc.state().workers.length };
    return real(name, spec);
  };
  const out = await start();
  expect(out.ok).toBe(true);
  expect(seen).toEqual({ busy: "start_worker", workers: 0 });
  const w = rig.svc.state().workers[0]!;
  expect(w.wantRunning).toBe(true);
  expect(rig.svc.state().tasks[0]!.busy).toBeUndefined();
});

test("start_worker rolls back when the task was cancelled meanwhile", async () => {
  const { taskId, start } = await startedTask();
  const real = rig.sessions.create;
  rig.sessions.create = async (name, spec) => {
    const row = await real(name, spec);
    await mutateOf(rig)((d) => { d.tasks.find((t: any) => t.id === taskId).state = "cancelled"; });
    return row;
  };
  const out = await start();
  expect(out.ok).toBe(false);
  expect(rig.svc.state().workers).toHaveLength(0);
  const row = [...rig.rows.values()].find((r) => r.leadTaskId === taskId)!;
  expect(row.archived).toBe(true);
  expect(rig.stopped).toContain(row.id);
  expect(rig.started).not.toContain(row.id);
  expect(rig.svc.state().tasks[0]!.busy).toBeUndefined();
});

test("a start that fails leaves the worker stopped and raises worker_exited", async () => {
  const { start } = await startedTask();
  rig.onStart = () => { throw new Error("spawn failed"); };
  const out = await start();
  expect(out.ok).toBe(false);
  const w = rig.svc.state().workers[0]!;
  expect(w.wantRunning).toBe(false);
  expect(w.stoppedAt).toBeDefined();
  const open = rig.svc.state().needsYou.filter((n) => n.kind === "worker_exited" && !n.resolvedAt);
  expect(open).toHaveLength(1);
  expect(open[0]!.workerId).toBe(w.sessionId);
  expect(rig.svc.state().tasks[0]!.busy).toBeUndefined();
});

test("a task with no base cuts its agent's copy from the project's HEAD, and a task with one from its base", async () => {
  const { taskId, start } = await startedTask();
  const base = rig.svc.state().tasks[0]!.integration?.base;
  expect(base).toBeTruthy();
  const specs: { baseBranch?: string }[] = [];
  const real = rig.sessions.create;
  rig.sessions.create = (name, spec) => {
    specs.push({ ...(spec?.baseBranch !== undefined ? { baseBranch: spec.baseBranch } : {}) });
    return real(name, spec);
  };
  expect((await start()).ok).toBe(true);
  await mutateOf(rig)((d) => { delete d.tasks.find((t: any) => t.id === taskId).integration; });
  expect((await start()).ok).toBe(true);
  expect(specs).toEqual([{ baseBranch: base }, {}]);
});
