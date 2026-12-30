import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import { ANSWER_FILE_MAX_BYTES, answerPath, readAnswers } from "../../src/lead/answers";
import { autoCloseFinished } from "../../src/lead/commands/tasks";
import { DAY_MS, GET_STATE_RESULT_CHARS, isAnswered, isAnswerNew, type LeadStoreState } from "../../src/lead/contracts";
import { doneLogPath, doneRecordFor } from "../../src/lead/done-log";
import { leadAdvertSummary } from "../../src/lead/lead-advert";
import type { LeadCtx } from "../../src/lead/service";
import { addProjectWorker, LOCAL, REMOTE, makeRig, openLeadRow, provenTask, restartedService, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;
const leadEvents = () => rig.injected.filter((l) => l.kind === "lead-event").map((l) => l.text).join("\n");
const mutate = (fn: (d: LeadStoreState) => void) => ctxOf().mutate(fn);
const stored = (taskId: string) => readAnswers(rig.abDir, "p", taskId);
/** The kept answers as the orchestrator is given them, without the times. */
const forLead = (taskId: string) => stored(taskId)!.answers.map(({ at: _at, ...a }) => a);
/** What is kept, as each answer's goal titles and text. */
const said = (taskId: string) => stored(taskId)?.answers.map((a) => [...a.goals.map((g) => g.title), a.text]);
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
  await addProjectWorker(rig, taskId, { running: true });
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
    const { id, title } = task().goals[0]!;
    expect(stored(taskId)).toEqual({ answers: [{ goals: [{ id, title }], text: LONG.slice(0, LONG.lastIndexOf("\nNow:")), at: expect.any(Number) }] });
    expect(await ask(taskId)).toEqual({ ...stored(taskId) });
    expect(await ask(taskId, REMOTE)).toEqual({ ...stored(taskId) });
  });

  test("the newest report with the cited words is the one kept", async () => {
    const { taskId, report, done } = await folderTask();
    await report("The clock drifts. First look.", 1_000);
    await report("The clock drifts. Second look.", 2_000);
    await report("Tidied my notes.", 3_000);
    expect((await done(0, "The clock drifts.")).ok).toBe(true);
    expect(said(taskId)).toEqual([["Find the cause", "The clock drifts. Second look."]]);
  });

  test("two goals proved by one report share an answer", async () => {
    const { taskId, report, done } = await folderTask(["Find the cause", "Name the fix"]);
    await report("The clock drifts. Freeze it.");
    await done(0, "The clock drifts.");
    await done(1, "Freeze it.");
    expect(said(taskId)).toEqual([["Find the cause", "Name the fix", "The clock drifts. Freeze it."]]);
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
    expect(said(taskId)).toEqual([["Find the cause", "The clock drifts."], ["Name the fix", "Freeze it."]]);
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
      expect(said(taskId)).toEqual([["Find the cause", "The clock drifts."]]);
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

  test("a report too long to hold is bounded, and its end stays citable", async () => {
    const { taskId, report, done } = await folderTask();
    await report(`START\n${"filler line of the report\n".repeat(40_000)}The clock drifts.`);
    expect(ctxOf().fullReports.get("pw1")![0]!.text.length).toBeLessThan(ANSWER_FILE_MAX_BYTES + 5_000);
    expect((await done(0, "The clock drifts.")).ok).toBe(true);
    expect(stored(taskId)!.answers).toMatchObject([{ text: expect.stringMatching(/^START/), endCut: true }]);
  });
});

/** A started task with a branch and its agent, which has reported. */
async function branchTask(report: string, merge = false) {
  rig = makeRig();
  const p = await provenTask(rig, { merge });
  rig.svc.onWorkerTurnEnd(p.workerId, { stopReason: "end_turn", reportTail: report, at: Date.now() } as never);
  const done = (goalId: string, citation: string) => rig.call(p.id, "mark_goal_done", { goalId, summary: "fixed", citation });
  return { ...p, done };
}

const PASSES = "bun test passes at abc1234.";
const BOTH = `${PASSES} Merged into main at def5678.`;

describe("a task with a branch", () => {
  test("keeps the report and is not answered by it", async () => {
    const t = await branchTask(PASSES);
    expect((await t.done(t.goalId, PASSES)).ok).toBe(true);
    expect(t.task().state).toBe("done");
    expect(t.task().answeredAt).toBe(t.task().finishedAt!);
    expect(isAnswered(t.task())).toBe(false);
    const row = rig.svc.wire().tasks.find((x) => x.id === t.taskId)!;
    expect(row).toMatchObject({ reportAt: t.task().answeredAt });
    expect(row).not.toHaveProperty("answeredAt");
    expect(await ask(t.taskId)).toEqual({ answers: [{ goals: [{ id: t.goalId, title: "Fix it" }], text: PASSES, at: expect.any(Number) }] });
    expect(await ask(t.taskId, REMOTE)).toEqual({ ...stored(t.taskId) });
    expect(leadEvents()).not.toContain("Answered");
  });

  test("two goals proved by one report share an answer", async () => {
    const t = await branchTask(BOTH, true);
    await t.done(t.goalId, PASSES);
    await t.done(t.mergeGoalId!, "Merged into main at def5678.");
    expect(said(t.taskId)).toEqual([["Fix it", "Merge it", BOTH]]);
  });

  test("a waived goal keeps nothing", async () => {
    const t = await branchTask("I could not run the tests.");
    await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "x", askUser: true });
    const card = rig.svc.state().needsYou.find((n) => n.kind === "no_proof" && n.resolvedAt === undefined)!;
    await rig.svc.request({ kind: "answer_needs_you", needsYouId: card.id, choice: "mark_done_anyway" } as never, LOCAL);
    expect(t.task().state).toBe("done");
    expect(t.task().answeredAt).toBeUndefined();
    await expect(ask(t.taskId)).rejects.toMatchObject({ code: "ANSWER_NOT_FOUND", message: "No answer is kept for that task." });
  });

  test("the orchestrator reads nothing new about it, open or closed", async () => {
    const t = await branchTask(PASSES);
    await t.done(t.goalId, PASSES);
    const read = async (args: object = {}) => {
      const r = await rig.call(t.id, "get_state", args);
      if (!r.ok) throw new Error(JSON.stringify(r));
      return r.result as Record<string, any>;
    };
    const quiet = async () => {
      for (const args of [{}, { taskIds: [t.taskId] }, { search: "login" }]) {
        const text = JSON.stringify(await read(args));
        expect(text).not.toContain("answerKept");
        expect(text).not.toContain('"answers"');
      }
    };
    await quiet();
    await rig.svc.request({ kind: "close_task", taskId: t.taskId } as never, LOCAL);
    await quiet();
    expect(ctxOf().fullReports.size).toBe(0);
    expect(await ask(t.taskId)).toEqual({ ...stored(t.taskId) });
    expect((await dropTask(t.taskId)).answer).toBe(true);
    expect((await read({ search: "login" })).matches[0]).not.toHaveProperty("answerKept");
    expect((await rig.call(t.id, "get_state", { taskIds: [t.taskId] })).ok).toBe(false);
    expect(await ask(t.taskId)).toEqual({ ...stored(t.taskId) });
  });
});

async function answered() {
  const t = await folderTask();
  await t.report("The clock drifts, says the zebra log.");
  await t.done(0, "The clock drifts, says the zebra log.");
  return t;
}

/** Puts these in place of what is kept, each under a goal of its own. */
function keep(taskId: string, texts: string[], olderDropped = false) {
  const answers = texts.map((text, n) => ({ goals: [{ id: `k${n}`, title: `Goal ${n}` }], text }));
  writeFileSync(answerPath(rig.abDir, "p", taskId)!, JSON.stringify({ answers, ...(olderDropped ? { olderDropped } : {}) }));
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
    expect(rig.svc.wire().tasks.find((t) => t.id === taskId)).toMatchObject({ state: "done", reportAt: at, answeredAt: at });
    expect(await rig.svc.request({ kind: "get_task", taskId } as never, LOCAL)).toMatchObject({ id: taskId, answeredAt: at });
    expect(leadAdvertSummary(rig.svc.state())).toMatchObject({ tasks: 0, unfinished: 0 });
    await mutate((d) => void delete d.tasks[0]!.answeredAt);
    expect(leadAdvertSummary(rig.svc.state())).toMatchObject({ tasks: 1, unfinished: 0 });
  });

  test("the timer marks an answered task Done after the user's period, and the answer stays", async () => {
    const { taskId, task } = await answered();
    const kept = stored(taskId);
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
    expect(await ask(taskId)).toEqual({ ...kept });
  });

  test("it is there after a restart, and after the store has dropped the task", async () => {
    const { taskId } = await answered();
    expect((await dropTask(taskId)).answer).toBe(true);
    const again = restartedService(rig);
    await again.svc.start();
    expect(await again.svc.request({ kind: "get_answer", taskId } as never, LOCAL)).toEqual({ ...stored(taskId) });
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
    expect(full.answers).toEqual(forLead(taskId));
    expect(full.olderAnswersDropped).toBeUndefined();
    expect(full.answerKept).toBeUndefined();
  });

  test("taskIds gives it from the done record alone, and an unknown id beside it is named", async () => {
    const { id, taskId } = await answered();
    await dropTask(taskId);
    const r = await read(id, { taskIds: [taskId, "nope"] });
    expect(r.tasks).toMatchObject([{ id: taskId, title: "Flaky login", recordOnly: true, noBranch: true, answers: forLead(taskId) }]);
    expect(r.notFound).toEqual(["nope"]);
  });

  test("a very long answer is cut in the middle, within the size of a result", async () => {
    const { id, taskId } = await answered();
    keep(taskId, [`START${"x".repeat(200_000)}END`]);
    for (const dropped of [false, true]) {
      if (dropped) await dropTask(taskId);
      const r = await read(id, { taskIds: [taskId] });
      expect(JSON.stringify({ ok: true, result: r }).length).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
      expect(r.tasks[0].answers).toMatchObject([{ text: expect.stringMatching(/START[^]*characters of this answer left out here[^]*END/) }]);
      expect(r.omitted.join(" ")).toContain("The kept answers are cut where marked.");
    }
  });

  test("several long answers are cut each in its own middle, and a short one stays whole", async () => {
    const { id, taskId } = await answered();
    keep(taskId, [`A1${"x".repeat(90_000)}A2`, "Short.", `C1${"x".repeat(90_000)}C2`], true);
    for (const dropped of [false, true]) {
      if (dropped) await dropTask(taskId);
      const r = await read(id, { taskIds: [taskId] });
      expect(JSON.stringify({ ok: true, result: r }).length).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
      const { answers, olderAnswersDropped } = r.tasks[0];
      expect(answers.map((a: any) => a.goals[0].id)).toEqual(["k0", "k1", "k2"]);
      expect(answers[0].text).toMatch(/^A1[^]*characters of this answer left out here[^]*A2$/);
      expect(answers[1].text).toBe("Short.");
      expect(answers[2].text).toMatch(/^C1[^]*characters of this answer left out here[^]*C2$/);
      expect(olderAnswersDropped).toBe(true);
    }
  });

  test("more answers than fit at any length leave out the oldest and say how many", async () => {
    const { id, taskId } = await answered();
    keep(taskId, Array.from({ length: 300 }, (_, n) => `${n} ${"x".repeat(500)}`));
    const r = await read(id, { taskIds: [taskId] });
    expect(JSON.stringify({ ok: true, result: r }).length).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    const { answers } = r.tasks[0];
    expect(answers.at(-1).goals[0].id).toBe("k299");
    expect(r.omitted.join(" ")).toContain(`${300 - answers.length} older kept answers of this task are not listed.`);
  });

  test("the last report is given once: in the answer, or by itself while no answer has it", async () => {
    const { id, taskId, report, done } = await folderTask();
    await report(LONG);
    const read1 = (await read(id, { taskIds: [taskId] })).tasks[0].workers[0].lastReport;
    expect(read1.text).toContain("ask the agent if you need them");
    await done(0, "The clock drifts between the two calls.");
    const row = (await read(id, { taskIds: [taskId] })).tasks[0];
    expect(row.answers[0].text).toContain("The clock drifts");
    expect(row.workers[0].lastReport).toEqual({ at: read1.at });
    await report("One more thing.");
    expect((await read(id, { taskIds: [taskId] })).tasks[0].workers[0].lastReport.text).toBe("One more thing.");
  });

  test("a file that is gone does not fail the read", async () => {
    const { id, taskId } = await answered();
    rmSync(answerPath(rig.abDir, "p", taskId)!);
    const row = (await read(id, { taskIds: [taskId] })).tasks[0];
    expect(row).toMatchObject({ id: taskId, answerKept: true });
    expect(row.answers).toBeUndefined();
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
    expect(r.omitted.join(" ")).toContain("taskIds reads the answers of one marked answerKept");
  });

  test("a search reads a bounded number of answers and says how many it left", async () => {
    const { id } = await answered();
    const rows = Array.from({ length: 130 }, (_, n) => ({
      id: `old${n}`, title: "Old", state: "done", finishedAt: n + 1, closedAt: n + 1, n: 1, m: 1, branches: [], mergedInto: [], noBranch: true, answer: true,
    }));
    for (const r of rows) keep(r.id, ["giraffe"]);
    writeFileSync(doneLogPath(rig.abDir, "p"), rows.map((r) => `${JSON.stringify(r)}\n`).join(""));
    const r = await read(id, { search: "giraffe" });
    expect(r.matches[0].id).toBe("old129");
    // The task still in the store is newer than all of them, so its answer is one of those read.
    expect(r.matches).toHaveLength(99);
    expect(r.omitted.join(" ")).toContain("the answers of 31 older tasks were not searched");
  });
});
