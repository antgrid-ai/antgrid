import { afterEach, expect, test } from "bun:test";
import { randomUUID } from "node:crypto";
import { MAX_WORKERS_STORED } from "../../src/lead/contracts";
import { LOCAL, draftTask, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

async function startedTask() {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const { taskId } = await draftTask(rig, id);
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  const start = () =>
    rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Fix the bug." });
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
  const base = rig.svc.state().tasks[0]!.base?.branch;
  expect(base).toBeTruthy();
  const specs: { baseBranch?: string }[] = [];
  const real = rig.sessions.create;
  rig.sessions.create = (name, spec) => {
    specs.push({ ...(spec?.baseBranch !== undefined ? { baseBranch: spec.baseBranch } : {}) });
    return real(name, spec);
  };
  expect((await start()).ok).toBe(true);
  await mutateOf(rig)((d) => {
    const t = d.tasks.find((x: any) => x.id === taskId);
    delete t.base;
    for (const w of d.workers) w.gone = true;
  });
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
  const updates = () => instructionTexts().filter((t) => t.includes("The decisions for this task, in the user"));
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
  expect(instructionTexts().filter((t) => t.includes("The decisions for this task, in the user"))).toHaveLength(0);
});

const settle = () => new Promise((r) => setTimeout(r, 100));
const updatesTo = (workerId: string) =>
  rig.injected
    .filter((l) => l.kind === "lead-instruction" && l.sessionId === workerId)
    .map((l) => l.text)
    .filter((t) => t.includes("The decisions for this task, in the user"));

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
  const second = await draftTask(rig, id, 2);
  await rig.svc.request({ kind: "start_task", taskId: second.taskId } as never, LOCAL);
  expect((await start()).ok).toBe(true);
  const plain = instructionTexts().at(-1)!;
  const body = plain.slice(plain.indexOf("You are working on one part"), plain.indexOf("\n----- END INSTRUCTION"));
  // The rules and the goal lines without the instruction: what any start of this task spends.
  const fixed = body.length - "Fix the bug.".length;

  const quote = "keep the settings page layout exactly as it is today, with every row in the same place and the same order";
  const said = await rig.svc.request({ kind: "say", text: `please ${quote}` } as never, LOCAL);
  const r = await rig.call(id, "record_decision", { taskId: second.taskId, text: "Keep the settings layout", quote, userMessageId: String(said.messageId) });
  expect(r.ok).toBe(true);
  await settle();

  // Room for the header and the tail line, not for the decision itself; the second branch name is one character longer.
  const instruction = "x".repeat(4096 - fixed - 1 - 180);
  const started = await rig.call(id, "start_worker", { taskId: second.taskId, tool: "claude-code", name: "Second", instruction });
  expect(started.ok).toBe(true);
  const workerId = String((started as unknown as { result: { workerId: string } }).result.workerId);
  const first = rig.injected.find((l) => l.kind === "lead-instruction" && l.sessionId === workerId)!.text;
  expect(first).toContain("Decisions the user made, in their words.");
  expect(first).toContain("- ...and 1 more decisions, in Antgrid's next message.");
  expect(first).not.toContain(quote);
  await settle();
  expect(updatesTo(workerId)).toHaveLength(1);
  expect(updatesTo(workerId)[0]).toContain(quote);
});

test("long goal quotes are cut before the user's decisions leave the first message", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const words = "keep every setting where it is today ".repeat(8).trim();
  const twin = async (n: string) => {
    const said = await rig.svc.request({ kind: "say", text: `please ${words}` } as never, LOCAL);
    const msg = String(said.messageId);
    const made = await rig.call(id, "create_task", {
      title: `Twin ${n}`, short: `Twin ${n}`, areas: [`area-${n}`], userMessageIds: [msg],
      goals: [{ title: "Keep it", quote: words, userMessageId: msg, proof: { kind: "report" }, expects: "the commit" }],
    });
    const taskId = String((made as unknown as { result: { taskId: string } }).result.taskId);
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    return { taskId, msg };
  };
  const a = await twin("A");
  const b = await twin("B");
  const startOn = async (taskId: string, instruction: string) => {
    const r = await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Keeper", instruction });
    expect(r.ok).toBe(true);
    const workerId = String((r as unknown as { result: { workerId: string } }).result.workerId);
    return { workerId, first: rig.injected.find((l) => l.kind === "lead-instruction" && l.sessionId === workerId)!.text };
  };
  const plain = (await startOn(a.taskId, "x")).first;
  const fixed = plain.slice(plain.indexOf("You are working on one part"), plain.indexOf("\n----- END INSTRUCTION")).length - 1;

  const decision = "no push and no pull request";
  const said = await rig.svc.request({ kind: "say", text: `for twin B: ${decision}` } as never, LOCAL);
  const decided = await rig.call(id, "record_decision", { taskId: b.taskId, text: "No push", quote: decision, userMessageId: String(said.messageId) });
  expect(decided.ok).toBe(true);
  await settle();
  // With the whole quote there is no room even for the block's header; cut to 120 characters there is.
  const { workerId, first } = await startOn(b.taskId, "x".repeat(4096 - fixed - 60));
  expect(first).toContain("Decisions the user made, in their words.");
  expect(first).toContain(`- "${decision}"`);
  expect(first).not.toContain(words);
  expect(first).toContain(words.slice(0, 100));
  await settle();
  expect(updatesTo(workerId)).toHaveLength(0);
  expect(rig.svc.state().workers.find((w) => w.sessionId === workerId)!.decisionIdsSent).toHaveLength(1);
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

test("a task has one agent: a second start is refused until the first is gone", async () => {
  const { id, taskId, start } = await startedTask();
  expect((await start()).ok).toBe(true);
  const again = await start();
  expect(again.ok).toBe(false);
  expect(!again.ok && again.error.code).toBe("WORKER_LIMIT");
  expect(!again.ok && again.error.message).toContain("already has an agent");
  expect(rig.svc.state().workers).toHaveLength(1);
  // A stopped agent still holds the place: it is restarted, or handed to a fresh one.
  const workerId = rig.svc.state().workers[0]!.sessionId;
  expect((await rig.call(id, "stop_worker", { workerId })).ok).toBe(true);
  expect((await start()).ok).toBe(false);
  void taskId;
});

test("a new-branch task starts its agent on exactly the named branch", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "fix the login bug on a branch called fix/login" } as never, LOCAL);
  const msg = String(said.messageId);
  const made = await rig.call(id, "create_task", {
    title: "Fix login", short: "Login", areas: ["auth"], userMessageIds: [msg],
    goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msg, proof: { kind: "report" }, expects: "the commit" }],
    newBranch: { name: "fix/login", userMessageId: msg },
  });
  expect(made.ok).toBe(true);
  const taskId = rig.svc.state().tasks[0]!.id;
  expect(rig.svc.state().tasks[0]!.newBranch?.name).toBe("fix/login");
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  expect((await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Fix the bug." })).ok).toBe(true);
  expect(rig.svc.state().workers[0]!.branch).toBe("fix/login");
});

test("a new branch whose name exists or belongs to another task is BRANCH_EXISTS", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const said = await rig.svc.request({ kind: "say", text: "fix the login bug on a branch called fix/login" } as never, LOCAL);
  const msg = String(said.messageId);
  const make = (name: string) =>
    rig.call(id, "create_task", {
      title: `Fix ${name}`, short: "Login", areas: ["auth"], userMessageIds: [msg],
      goals: [{ title: "Fix it", quote: "fix the login bug", userMessageId: msg, proof: { kind: "report" }, expects: "the commit" }],
      newBranch: { name, userMessageId: msg },
    });
  expect((await make("fix/login")).ok).toBe(true);
  const dup = await make("fix/login");
  expect(!dup.ok && dup.error.code).toBe("BRANCH_EXISTS");
  const existing = await make("development");
  expect(!existing.ok && existing.error.code).toBe("BRANCH_EXISTS");
});

test("a branch task's first message names the evidence folder and keeps the copy rules", async () => {
  const { start } = await startedTask();
  expect((await start()).ok).toBe(true);
  const text = instructionTexts().at(-1)!;
  expect(text).toContain("If a goal asks for a file as evidence, save it in ");
  expect(text).toContain("It is your own copy of the project.");
  expect(text).not.toContain("Name the file(s)");
});

/** Rows that each still own a copy, so none of them can make room. */
const fillRows = (r: Rig, upTo: number) =>
  mutateOf(r)((d) => {
    for (let i = d.workers.length; i < upTo; i++) {
      d.workers.push({
        sessionId: `pad-${i}`, taskId: "pad", tool: "claude-code", name: "Pad", branch: `pad-${i}`,
        checkoutKind: "managed-worktree", startedAt: 1, wantRunning: false, profile: { checkoutPath: r.repo },
      });
    }
  });

/** Counts the sessions made from here on. */
function countCreates(r: Rig): () => number {
  const real = r.sessions.create;
  let n = 0;
  r.sessions.create = (name, spec) => {
    n += 1;
    return real(name, spec);
  };
  return () => n;
}

test("start_worker with no room for a row is refused before it makes a session or a copy", async () => {
  const { start } = await startedTask();
  await fillRows(rig, MAX_WORKERS_STORED);
  const creates = countCreates(rig);
  const out = await start();
  expect(!out.ok && out.error).toMatchObject({ code: "WORKER_LIMIT" });
  expect(!out.ok && out.error.message).toContain("mark finished tasks done");
  expect(creates()).toBe(0);
  expect(rig.records.size).toBe(0);
  expect(rig.svc.state().tasks[0]!.busy).toBeUndefined();
});

test("a fresh restart with no room for a row is refused before it makes a session", async () => {
  const { id, start } = await startedTask();
  await start();
  const workerId = rig.svc.state().workers[0]!.sessionId;
  await rig.call(id, "stop_worker", { workerId });
  await fillRows(rig, MAX_WORKERS_STORED);
  const creates = countCreates(rig);
  const out = await rig.call(id, "restart_worker", { workerId, fresh: true });
  expect(!out.ok && out.error).toMatchObject({ code: "WORKER_LIMIT" });
  expect(creates()).toBe(0);
});

test("a fresh restart that cannot be recorded puts its new session away", async () => {
  const { id, start } = await startedTask();
  await start();
  const workerId = rig.svc.state().workers[0]!.sessionId;
  await rig.call(id, "stop_worker", { workerId });
  const real = rig.sessions.create;
  let made = "";
  rig.sessions.create = async (name, spec) => {
    const row = await real(name, spec);
    made = row.id;
    await fillRows(rig, MAX_WORKERS_STORED);
    return row;
  };
  const out = await rig.call(id, "restart_worker", { workerId, fresh: true });
  expect(!out.ok && out.error).toMatchObject({ code: "WORKER_LIMIT" });
  expect(made).not.toBe("");
  expect(rig.rows.get(made)!.archived).toBe(true);
  expect(rig.svc.state().tasks[0]!.busy).toBeUndefined();
});

/** Gives the task a second goal, "Docs", that is not started. */
async function addDocs(): Promise<string> {
  const docsId = randomUUID();
  await mutateOf(rig)((d) => { d.tasks[0].goals.push({ ...d.tasks[0].goals[0], id: docsId, title: "Docs", ref: "G2" }); });
  return docsId;
}

/** The user drops these goals while the next session is being created. */
function dropDuringCreate(...goalIds: string[]): void {
  const real = rig.sessions.create;
  rig.sessions.create = async (name, spec) => {
    const row = await real(name, spec);
    for (const goalId of goalIds) await rig.svc.request({ kind: "drop_goal", goalId } as never, LOCAL);
    return row;
  };
}

const toldTo = (sessionId: string) => rig.injected.filter((l) => l.sessionId === sessionId).map((l) => l.text).join("\n");

test("a goal dropped while the agent is being created is left out of its first message", async () => {
  const { start } = await startedTask();
  dropDuringCreate(await addDocs());
  const out = await start();
  expect(out.ok).toBe(true);
  const text = toldTo(rig.svc.state().workers[0]!.sessionId);
  expect(text).toContain("G1: Fix it");
  expect(text).not.toContain("Docs");
});

test("a fresh agent is not given a goal dropped while it was being created", async () => {
  const { id, start } = await startedTask();
  const docsId = await addDocs();
  await start();
  const old = rig.svc.state().workers[0]!.sessionId;
  await rig.call(id, "stop_worker", { workerId: old });
  dropDuringCreate(docsId);
  const out = await rig.call(id, "restart_worker", { workerId: old, fresh: true });
  if (!out.ok) throw new Error(JSON.stringify(out));
  const text = toldTo(String((out.result as { workerId: string }).workerId));
  expect(text).toContain("G1: Fix it");
  expect(text).not.toContain("Docs");
});

test("an agent whose goals were all dropped while it was being created is told to wait", async () => {
  const { start } = await startedTask();
  dropDuringCreate(rig.svc.state().tasks[0]!.goals[0]!.id);
  const out = await start();
  if (!out.ok) throw new Error(JSON.stringify(out));
  expect((out.result as { note?: string }).note).toContain("told to wait");
  const text = toldTo(rig.svc.state().workers[0]!.sessionId);
  expect(text).toContain("Do no work yet");
  expect(text).not.toContain("Fix the bug.");
});
