import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { answerPath, readAnswer } from "../../src/lead/answers";
import { autoCloseFinished } from "../../src/lead/commands/tasks";
import { DAY_MS, GET_STATE_RESULT_CHARS, isAnswered, isAnswerNew, type LeadStoreState } from "../../src/lead/contracts";
import { doneLogPath, doneRecordFor } from "../../src/lead/done-log";
import { leadAdvertSummary } from "../../src/lead/lead-advert";
import type { LeadCtx } from "../../src/lead/service";
import { LOCAL, REMOTE, makeRig, openLeadRow, provenTask, restartedService, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;
const leadEvents = () => rig.injected.filter((l) => l.kind === "lead-event").map((l) => l.text).join("\n");
const mutate = (fn: (d: LeadStoreState) => void) => ctxOf().mutate(fn);
const stored = (taskId: string) => readAnswer(rig.abDir, "p", taskId);
const ask = (taskId: string, who = LOCAL) => rig.svc.request({ kind: "get_answer", taskId } as never, who);

const goal = (msgId: string, title: string) => ({
  title, quote: "why the login test is flaky", userMessageId: msgId, proof: { kind: "report" }, expects: "the cause named in the report",
});

/** A started task in the project folder with one agent on it. */
async function folderTask(titles = ["Find the cause"]) {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const msgId = String((await rig.svc.request({ kind: "say", text: "look into why the login test is flaky, change nothing" } as never, LOCAL)).messageId);
  const made = await rig.call(id, "create_task", {
    title: "Flaky login", short: "Flaky", areas: ["auth"], userMessageIds: [msgId], goals: titles.map((t) => goal(msgId, t)), noBranch: true,
  });
  if (!made.ok) throw new Error(JSON.stringify(made));
  const taskId = String((made.result as { taskId: string }).taskId);
  await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
  rig.rows.set("pw1", { id: "pw1", name: "Reader", tool: "claude-code", leadTaskId: taskId, checkoutId: "main", running: true } as never);
  await mutate((d) => {
    d.workers.push({
      sessionId: "pw1", taskId, tool: "claude-code", name: "Reader", branch: null, checkoutKind: "project",
      startedAt: 1, wantRunning: true, profile: { checkoutPath: rig.repo },
    } as never);
  });
  const task = () => rig.svc.state().tasks.find((t) => t.id === taskId)!;
  const report = (text: string, at = Date.now()) =>
    rig.svc.onWorkerTurnEnd("pw1", { stopReason: "end_turn", reportTail: text, at } as never);
  const done = (n: number, citation: string) => rig.call(id, "mark_goal_done", { goalId: task().goals[n]!.id, summary: "found it", citation });
  return { id, msgId, taskId, task, report, done };
}

/** Longer than what the bridge passes on of a report, so the middle is only in the whole one. */
const LONG = `The clock drifts between the two calls.\n${"filler line of the report\n".repeat(600)}MIDDLE-FACT\n${"more filler in the report\n".repeat(600)}Not verified: none\nNot done: none\nNow: finished reading`;

describe("marking a goal done", () => {
  test("keeps the agent's whole report, and the task is answered", async () => {
    const { taskId, task, report, done } = await folderTask();
    await report(`\u001b[1m${LONG}\u001b[0m`);
    const r = await done(0, "The clock drifts between the two calls.");
    expect(r.ok).toBe(true);
    expect(JSON.stringify(r)).not.toContain("filler");
    expect(isAnswered(task())).toBe(true);
    expect(task().answeredAt).toBe(task().finishedAt!);
    const text = stored(taskId)!;
    expect(text.startsWith("## Find the cause\n\nThe clock drifts between the two calls.\n")).toBe(true);
    expect(text).toContain("MIDDLE-FACT");
    expect(text.endsWith("Not verified: none\nNot done: none\n")).toBe(true);
    expect(text).not.toContain("\u001b");
    expect((await ask(taskId)).text).toBe(text);
    expect((await ask(taskId, REMOTE)).text).toBe(text);
  });

  test("the newest report with the cited words is the one kept", async () => {
    const { taskId, report, done } = await folderTask();
    await report("The clock drifts. First look.", 1_000);
    await report("The clock drifts. Second look.", 2_000);
    await report("Tidied my notes.", 3_000);
    expect((await done(0, "The clock drifts.")).ok).toBe(true);
    expect(stored(taskId)).toBe("## Find the cause\n\nThe clock drifts. Second look.\n");
  });

  test("two goals proved by one report share a section", async () => {
    const { taskId, report, done } = await folderTask(["Find the cause", "Name the fix"]);
    await report("The clock drifts. Freeze it.");
    await done(0, "The clock drifts.");
    await done(1, "Freeze it.");
    expect(stored(taskId)).toBe("## Find the cause · Name the fix\n\nThe clock drifts. Freeze it.\n");
  });

  test("a follow-up adds its answer, and the task is not answered while it is open", async () => {
    const { id, msgId, taskId, task, report, done } = await folderTask();
    await report("The clock drifts.");
    await done(0, "The clock drifts.");
    const first = task().answeredAt;
    expect((await rig.call(id, "add_goal", { taskId, ...goal(msgId, "Name the fix") })).ok).toBe(true);
    expect(isAnswered(task())).toBe(false);
    expect(task().answeredAt).toBe(first);
    await report("Freeze it.");
    await done(1, "Freeze it.");
    expect(isAnswered(task())).toBe(true);
    expect(stored(taskId)).toBe("## Find the cause\n\nThe clock drifts.\n\n## Name the fix\n\nFreeze it.\n");
  });

  test("a follow-up that ends without an answer is not told as answered", async () => {
    const { id, msgId, taskId, task, report, done } = await folderTask();
    await report("The clock drifts.");
    await done(0, "The clock drifts.");
    expect(leadEvents()).toContain("Its answer is kept, and the user sees the task as Answered");
    await Bun.sleep(5);
    await rig.call(id, "add_goal", { taskId, ...goal(msgId, "Name the fix") });
    await rig.call(id, "mark_goal_done", { goalId: task().goals[1]!.id, summary: "x", askUser: true });
    const card = rig.svc.state().needsYou.find((n) => n.kind === "no_proof" && n.resolvedAt === undefined)!;
    await rig.svc.request({ kind: "answer_needs_you", needsYouId: card.id, choice: "mark_done_anyway" } as never, LOCAL);
    expect(isAnswered(task())).toBe(true);
    expect(isAnswerNew(task())).toBe(false);
    expect(leadEvents()).toContain("the user sees the task as Answered with its earlier answer");
  });

  test("a goal the user reopened and then waived is not told as answered again", async () => {
    const { id, task, report, done } = await folderTask();
    await report("The clock drifts.");
    await done(0, "The clock drifts.");
    await Bun.sleep(5);
    const goalId = task().goals[0]!.id;
    await rig.svc.request({ kind: "reopen_goal", goalId } as never, LOCAL);
    expect(isAnswered(task())).toBe(false);
    await rig.call(id, "mark_goal_done", { goalId, summary: "x", askUser: true });
    const card = rig.svc.state().needsYou.find((n) => n.kind === "no_proof" && n.resolvedAt === undefined)!;
    await rig.svc.request({ kind: "answer_needs_you", needsYouId: card.id, choice: "mark_done_anyway" } as never, LOCAL);
    expect(isAnswered(task())).toBe(true);
    expect(isAnswerNew(task())).toBe(false);
    expect(leadEvents()).toContain("the user sees the task as Answered with its earlier answer");
  });

  test("a citation that is refused keeps nothing", async () => {
    const { taskId, task, report, done } = await folderTask();
    await report("The clock drifts.");
    expect((await done(0, "The cache is stale and wrong.")).ok).toBe(false);
    expect(stored(taskId)).toBeUndefined();
    expect(task().answeredAt).toBeUndefined();
  });

  test("a store that refuses the change leaves the file as it was", async () => {
    const { taskId, report, done } = await folderTask();
    await report("The clock drifts.");
    const ctx = ctxOf() as { mutate: unknown };
    const real = ctx.mutate;
    ctx.mutate = async () => {
      expect(stored(taskId)).toContain("The clock drifts.");
      throw new Error("no");
    };
    await done(0, "The clock drifts.").catch(() => {});
    ctx.mutate = real;
    expect(stored(taskId)).toBeUndefined();
  });

  test("a file that cannot be written does not hold the goal up", async () => {
    const { taskId, task, report, done } = await folderTask();
    const folder = dirname(answerPath(rig.abDir, "p", taskId)!);
    mkdirSync(dirname(folder), { recursive: true });
    writeFileSync(folder, "in the way");
    await report("The clock drifts.");
    expect((await done(0, "The clock drifts.")).ok).toBe(true);
    expect(task().state).toBe("done");
    expect(task().answeredAt).toBeUndefined();
    await expect(ask(taskId)).rejects.toMatchObject({ code: "ANSWER_NOT_FOUND" });
  });

  test("a task with a branch keeps none", async () => {
    rig = makeRig();
    const p = await provenTask(rig, { merge: false });
    await rig.svc.onWorkerTurnEnd(p.workerId, { stopReason: "end_turn", reportTail: "bun test passes at abc1234.", at: Date.now() } as never);
    expect((await rig.call(p.id, "mark_goal_done", { goalId: p.goalId, summary: "fixed", citation: "bun test passes at abc1234." })).ok).toBe(true);
    expect(p.task().answeredAt).toBeUndefined();
    expect(stored(p.taskId)).toBeUndefined();
    await expect(ask(p.taskId)).rejects.toMatchObject({ code: "ANSWER_NOT_FOUND", message: "No answer is kept for that task." });
  });
});

async function answered() {
  const t = await folderTask();
  await t.report("The clock drifts, says the zebra log.");
  await t.done(0, "The clock drifts, says the zebra log.");
  return t;
}

/** Only the done record is left, as after the store has made room. */
async function dropTask(taskId: string) {
  await mutate((d) => {
    d.tasks.find((t) => t.id === taskId)!.closedAt = Date.now();
  });
  const row = doneRecordFor(rig.svc.state(), rig.svc.state().tasks.find((t) => t.id === taskId)!)!;
  writeFileSync(doneLogPath(rig.abDir, "p"), `${JSON.stringify(row)}\n`);
  await mutate((d) => {
    d.tasks = d.tasks.filter((t) => t.id !== taskId);
  });
  return row;
}

describe("where a kept answer shows", () => {
  test("the app's task rows and get_task carry the time, and the advert leaves the task out of review", async () => {
    const { taskId, task } = await answered();
    const at = task().answeredAt!;
    expect(rig.svc.wire().tasks.find((t) => t.id === taskId)).toMatchObject({ state: "done", answeredAt: at });
    expect(await rig.svc.request({ kind: "get_task", taskId } as never, LOCAL)).toMatchObject({ id: taskId, answeredAt: at });
    expect(leadAdvertSummary(rig.svc.state())).toMatchObject({ tasks: 0, unfinished: 0 });
    await mutate((d) => void delete d.tasks[0]!.answeredAt);
    expect(leadAdvertSummary(rig.svc.state())).toMatchObject({ tasks: 1, unfinished: 0 });
  });

  test("the timer marks an answered task Done after the user's period, and the answer stays", async () => {
    const { taskId, task } = await answered();
    const text = stored(taskId);
    const finishAt = async (at: number) => {
      await mutate((d) => {
        d.tasks[0]!.finishedAt = at;
        d.userMessages = [];
        d.cleanup = { lastPassAt: Date.now() - 1_000 };
      });
      await autoCloseFinished(ctxOf(), () => false);
    };
    await finishAt(Date.now() - 4 * DAY_MS);
    expect(task().closedAt).toBeUndefined();
    await finishAt(Date.now() - 6 * DAY_MS);
    expect(task().closedAt).toBeDefined();
    expect((await ask(taskId)).text).toBe(text);
  });

  test("it is there after a restart, and after the store has dropped the task", async () => {
    const { taskId } = await answered();
    expect((await dropTask(taskId)).answer).toBe(true);
    const again = restartedService(rig);
    await again.svc.start();
    expect((await again.svc.request({ kind: "get_answer", taskId } as never, LOCAL)).text).toBe(stored(taskId));
    expect(await again.svc.request({ kind: "list_done", offset: 0, limit: 10 } as never, LOCAL)).toMatchObject({ rows: [{ id: taskId, answer: true }] });
  });
});

describe("the orchestrator reading it", () => {
  const read = async (id: string, args: object = {}) => {
    const r = await rig.call(id, "get_state", args);
    if (!r.ok) throw new Error(JSON.stringify(r));
    return r.result as Record<string, any>;
  };

  test("the overview only says it is kept, and taskIds gives the text", async () => {
    const { id, taskId } = await answered();
    const entry = (await read(id)).finishedTasks[0];
    expect(entry).toMatchObject({ id: taskId, answerKept: true });
    expect(JSON.stringify(entry)).not.toContain("zebra");
    const full = (await read(id, { taskIds: [taskId] })).tasks[0];
    expect(full.answer).toBe(stored(taskId));
    expect(full.answerKept).toBeUndefined();
  });

  test("taskIds gives it from the done record alone, and an unknown id beside it is named", async () => {
    const { id, taskId } = await answered();
    await dropTask(taskId);
    const r = await read(id, { taskIds: [taskId, "nope"] });
    expect(r.tasks).toMatchObject([{ id: taskId, title: "Flaky login", recordOnly: true, noBranch: true, answer: stored(taskId) }]);
    expect(r.notFound).toEqual(["nope"]);
  });

  test("a very long answer is cut in the middle, within the size of a result", async () => {
    const { id, taskId } = await answered();
    writeFileSync(answerPath(rig.abDir, "p", taskId)!, `## A\n\nSTART${"x".repeat(200_000)}END\n`);
    for (const dropped of [false, true]) {
      if (dropped) await dropTask(taskId);
      const r = await read(id, { taskIds: [taskId] });
      expect(JSON.stringify({ ok: true, result: r }).length).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
      expect(r.tasks[0].answer).toMatch(/START[^]*characters of this answer left out here[^]*END/);
      expect(r.omitted.join(" ")).toContain("The kept answer is cut where marked.");
    }
  });

  test("the last report is given once: in the answer, or by itself while no answer has it", async () => {
    const { id, taskId, report, done } = await folderTask();
    await report(LONG);
    const read1 = (await read(id, { taskIds: [taskId] })).tasks[0].workers[0].lastReport;
    expect(read1.text).toContain("ask the agent if you need them");
    await done(0, "The clock drifts between the two calls.");
    const row = (await read(id, { taskIds: [taskId] })).tasks[0];
    expect(row.answer).toContain("The clock drifts");
    expect(row.workers[0].lastReport).toEqual({ at: read1.at });
    await report("One more thing.");
    expect((await read(id, { taskIds: [taskId] })).tasks[0].workers[0].lastReport.text).toBe("One more thing.");
  });

  test("a file that is gone does not fail the read", async () => {
    const { id, taskId } = await answered();
    rmSync(answerPath(rig.abDir, "p", taskId)!);
    const row = (await read(id, { taskIds: [taskId] })).tasks[0];
    expect(row).toMatchObject({ id: taskId, answerKept: true });
    expect(row.answer).toBeUndefined();
  });

  test("search finds words that are only in the answer, in the store and in the record", async () => {
    const { id, taskId } = await answered();
    // A goal's citation is searched too, and here it holds the same word.
    await mutate((d) => void (d.tasks[0]!.goals = []));
    expect((await read(id, { search: "flaky zebra" })).matches).toMatchObject([{ id: taskId, answerKept: true }]);
    expect((await read(id, { search: "giraffe" })).matches).toEqual([]);
    await dropTask(taskId);
    const r = await read(id, { search: "flaky zebra" });
    expect(r.matches).toMatchObject([{ id: taskId, recordOnly: true, answerKept: true }]);
    expect(r.omitted.join(" ")).toContain("taskIds reads the answer of one marked answerKept");
  });

  test("a search reads a bounded number of answers and says how many it left", async () => {
    const { id } = await answered();
    const rows = Array.from({ length: 130 }, (_, n) => ({
      id: `old${n}`, title: "Old", state: "done", finishedAt: n + 1, closedAt: n + 1, n: 1, m: 1, branches: [], mergedInto: [], noBranch: true, answer: true,
    }));
    const folder = dirname(answerPath(rig.abDir, "p", "x")!);
    for (const r of rows) writeFileSync(join(folder, `${r.id}.md`), "## A\n\ngiraffe\n");
    writeFileSync(doneLogPath(rig.abDir, "p"), rows.map((r) => `${JSON.stringify(r)}\n`).join(""));
    const r = await read(id, { search: "giraffe" });
    expect(r.matches[0].id).toBe("old129");
    // The task still in the store is newer than all of them, so its answer is one of those read.
    expect(r.matches).toHaveLength(99);
    expect(r.omitted.join(" ")).toContain("the answers of 31 older tasks were not searched");
  });
});
