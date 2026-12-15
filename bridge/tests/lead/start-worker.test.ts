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
  await mutateOf(rig)((d) => { const t = d.tasks.find((x: any) => x.id === taskId); delete t.integration; delete t.base; });
  expect((await start()).ok).toBe(true);
  expect(specs).toEqual([{ baseBranch: base }, {}]);
});

const instructionTexts = () => rig.injected.filter((l) => l.kind === "lead-instruction").map((l) => l.text);

async function decide(id: string, taskId: string | null, text: string, quote: string) {
  const msg = rig.svc.state().userMessages.find((m) => m.via === "chat")!;
  const r = await rig.call(id, "record_decision", { taskId, text, quote, userMessageId: msg.id });
  if (!r.ok) throw new Error(JSON.stringify(r));
  expect(r.ok).toBe(true);
}

test("a started agent's first message carries the task's decisions between the rules and its instruction", async () => {
  const { id, taskId, start } = await startedTask();
  await decide(id, taskId, "Bug number one first", "fix bug number 1");
  expect((await start()).ok).toBe(true);
  const text = instructionTexts().at(-1)!;
  const at = text.indexOf("Decisions the user made, in their words.");
  expect(at).toBeGreaterThan(-1);
  expect(text.indexOf('- "fix bug number 1"')).toBeGreaterThan(at);
  expect(text.indexOf("Fix the bug.")).toBeGreaterThan(text.indexOf('- "fix bug number 1"'));
});

test("without decisions the first message has no decisions block", async () => {
  const { start } = await startedTask();
  expect((await start()).ok).toBe(true);
  expect(instructionTexts().at(-1)!).not.toContain("Decisions the user made");
});

test("recording or undoing a decision tells each running agent once, and no one else", async () => {
  const { id, taskId, start } = await startedTask();
  expect((await start()).ok).toBe(true);
  const updates = () => instructionTexts().filter((t) => t.includes("The user changed the decisions for this task"));
  await decide(id, taskId, "Bug number one first", "fix bug number 1");
  await new Promise((r) => setTimeout(r, 100));
  expect(updates()).toHaveLength(1);
  const did = rig.svc.state().decisions[0]!.id;
  await rig.svc.request({ kind: "undo_decision", decisionId: did } as never, LOCAL);
  await new Promise((r) => setTimeout(r, 100));
  expect(updates()).toHaveLength(2);
  expect(updates()[1]).toContain("There are no decisions for this task now.");
  for (const t of updates()) expect(t.length).toBeLessThanOrEqual(4096);
});

test("a draft task with a decision sends no update", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const { taskId } = await draftTask(rig, id);
  await decide(id, taskId, "Bug number one first", "fix bug number 1");
  await new Promise((r) => setTimeout(r, 100));
  expect(instructionTexts().filter((t) => t.includes("changed the decisions"))).toHaveLength(0);
});

const settle = () => new Promise((r) => setTimeout(r, 100));
const updatesTo = (workerId: string) =>
  rig.injected
    .filter((l) => l.kind === "lead-instruction" && l.sessionId === workerId)
    .map((l) => l.text)
    .filter((t) => t.includes("The user changed the decisions for this task"));

test("restarting an agent tells it only of decisions that changed while it was stopped", async () => {
  const { id, taskId, start } = await startedTask();
  expect((await start()).ok).toBe(true);
  const workerId = rig.svc.state().workers[0]!.sessionId;

  expect((await rig.call(id, "stop_worker", { workerId })).ok).toBe(true);
  expect((await rig.call(id, "restart_worker", { workerId })).ok).toBe(true);
  await settle();
  expect(updatesTo(workerId)).toHaveLength(0);

  expect((await rig.call(id, "stop_worker", { workerId })).ok).toBe(true);
  await decide(id, taskId, "Bug number one first", "fix bug number 1");
  await settle();
  expect(updatesTo(workerId)).toHaveLength(0);
  expect((await rig.call(id, "restart_worker", { workerId })).ok).toBe(true);
  await settle();
  expect(updatesTo(workerId)).toHaveLength(1);
  expect(updatesTo(workerId)[0]).toContain('- "fix bug number 1"');
});

test("an instruction near the limit cuts the decisions block to its tail, and the rest follows in one update", async () => {
  const { id, taskId, start } = await startedTask();
  const goalId = rig.svc.state().tasks[0]!.goals[0]!.id;
  expect((await start()).ok).toBe(true);
  const plain = instructionTexts().at(-1)!;
  const preamble = plain.indexOf("\n\nFix the bug.") - plain.indexOf("You are working on one part");

  const quote = "keep the settings page layout exactly as it is today, with every row in the same place and the same order";
  const said = await rig.svc.request({ kind: "say", text: `please ${quote}` } as never, LOCAL);
  const r = await rig.call(id, "record_decision", { taskId, text: "Keep the settings layout", quote, userMessageId: String(said.messageId) });
  expect(r.ok).toBe(true);
  await settle();

  // Room for the header and the tail line, not for the decision itself.
  const instruction = "x".repeat(4096 - preamble - 4 - 200);
  const second = await rig.call(id, "start_worker", { taskId, goalIds: [goalId], tool: "claude-code", name: "Second", instruction });
  expect(second.ok).toBe(true);
  const workerId = String((second as unknown as { result: { workerId: string } }).result.workerId);
  const first = rig.injected.find((l) => l.kind === "lead-instruction" && l.sessionId === workerId)!.text;
  expect(first).toContain("Decisions the user made, in their words.");
  expect(first).toContain("- ...and 1 more decisions, in Antgrid's next message.");
  expect(first).not.toContain(quote);
  await settle();
  expect(updatesTo(workerId)).toHaveLength(1);
  expect(updatesTo(workerId)[0]).toContain(quote);
});

test("a fresh agent handed the work gets the decisions block too", async () => {
  const { id, taskId, start } = await startedTask();
  expect((await start()).ok).toBe(true);
  const workerId = rig.svc.state().workers[0]!.sessionId;
  await decide(id, taskId, "Bug number one first", "fix bug number 1");
  await settle();
  rig.svc.onWorkerExited(workerId, { exitCode: 2 });
  await settle();
  const card = rig.svc.state().needsYou.find((n) => n.kind === "worker_exited" && n.resolvedAt === undefined)!;
  const r = await rig.svc.request({ kind: "answer_needs_you", needsYouId: card.id, choice: "hand_to_fresh" } as never, LOCAL);
  const freshId = String(r.workerId);
  const first = rig.injected.find((l) => l.kind === "lead-instruction" && l.sessionId === freshId)!.text;
  expect(first).toContain("Decisions the user made, in their words.");
  expect(first).toContain('- "fix bug number 1"');
  expect(rig.svc.state().workers.find((w) => w.sessionId === freshId)!.decisionIdsSent).toHaveLength(1);
});
