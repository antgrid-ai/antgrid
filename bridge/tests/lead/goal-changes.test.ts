import { afterEach, describe, expect, test } from "bun:test";
import { randomUUID } from "node:crypto";
import { MAX_WORKERS_PER_LEAD, type LeadGoal, type LeadStoreState } from "../../src/lead/contracts";
import type { LeadCtx } from "../../src/lead/service";
import { buildLeadTaskDetail } from "../../src/lead/wire";
import { LOCAL, draftTask, makeRig, openLeadRow, provenTask, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);
const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;
const mutate = (fn: (d: LeadStoreState) => void) => ctxOf().mutate(fn);
const result = (r: { ok: boolean }) => {
  if (!r.ok) throw new Error(JSON.stringify(r));
  return (r as unknown as { result: Record<string, unknown> }).result;
};

async function say(text: string): Promise<string> {
  return String((await rig.svc.request({ kind: "say", text } as never, LOCAL)).messageId);
}

/** A started task with one agent and the goals "Fix it" and "Docs". */
async function twoGoals(over: { docs?: Partial<LeadGoal>; fix?: Partial<LeadGoal> } = {}) {
  rig = makeRig();
  const t = await provenTask(rig, { merge: false });
  const docsId = randomUUID();
  await mutate((d) => {
    const goals = d.tasks[0]!.goals;
    goals.push({ ...goals[0]!, id: docsId, title: "Docs", ref: "G2", quote: "run bun test", state: "active", dependsOn: [], ...over.docs });
    Object.assign(goals[0]!, over.fix);
  });
  const goalOf = (id: string) => t.task().goals.find((g) => g.id === id)!;
  const toAgent = () => rig.injected.filter((l) => l.sessionId === t.workerId).map((l) => l.text);
  const toLead = () => rig.injected.filter((l) => l.sessionId === t.id).map((l) => l.text).join("\n");
  const queuedForAgent = () => ctxOf().outbox.lines.filter((l) => l.sessionId === t.workerId);
  const drop = (goalId: string, extra: object = {}) => rig.call(t.id, "change_task", { taskId: t.taskId, op: "drop_goal", goalId, ...extra });
  const userDrop = (goalId: string) => rig.svc.request({ kind: "drop_goal", goalId } as never, LOCAL);
  /** The agent is in a turn; the Lead is not. */
  const midTurn = () => { rig.deliverable = new Set([t.id]); };
  return { ...t, docsId, goalOf, toAgent, toLead, queuedForAgent, drop, userDrop, midTurn };
}

const DONE = { state: "done", doneAt: 1 } as const;
const DROPPED = "dropped a goal";

describe("a dropped goal reaches the agent while other goals are left", () => {
  test("an idle agent is told at once, and the result says so", async () => {
    const t = await twoGoals();
    expect(result(await t.drop(t.docsId)).told).toEqual([{ workerId: t.workerId, status: "queued" }]);
    await until(() => t.toAgent().some((l) => l.includes(DROPPED)), "the line to the agent");
    const line = t.toAgent().find((l) => l.includes(DROPPED))!;
    expect(line).toContain('The user dropped a goal: "Docs", from the words "run bun test". Stop work on it.');
    expect(t.goalOf(t.docsId).state).toBe("dropped");
    expect(t.task().state).toBe("working");
  });

  test("an agent in a turn hears it at the turn's end", async () => {
    const t = await twoGoals();
    t.midTurn();
    expect(result(await t.drop(t.docsId)).told).toEqual([{ workerId: t.workerId, status: "queued" }]);
    expect(t.toAgent().some((l) => l.includes(DROPPED))).toBe(false);
    rig.deliverable = "all";
    ctxOf().outbox.drainAll();
    expect(t.toAgent().some((l) => l.includes(DROPPED))).toBe(true);
  });

  test("a paused task drops the goal and says its agent was not told", async () => {
    const t = await twoGoals();
    result(await rig.call(t.id, "change_task", { taskId: t.taskId, op: "pause" }));
    const r = result(await t.drop(t.docsId));
    expect(r.told).toEqual([{ workerId: t.workerId, status: "refused", code: "TASK_NOT_ACTIVE" }]);
    expect(t.goalOf(t.docsId).state).toBe("dropped");
    expect(t.queuedForAgent().some((l) => l.text.includes(DROPPED))).toBe(false);
  });

  test("a draft has no agent, so nothing is told", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    const goalId = rig.svc.state().tasks[0]!.goals[0]!.id;
    expect(result(await rig.call(id, "change_task", { taskId, op: "drop_goal", goalId }))).toEqual({});
  });

  test("dropping the same goal again tells nobody twice", async () => {
    const t = await twoGoals();
    await t.drop(t.docsId, { because: "the docs moved out" });
    const lines = t.queuedForAgent().length;
    const history = t.task().history.length;
    result(await t.drop(t.docsId, { because: "another reason" }));
    expect(t.queuedForAgent()).toHaveLength(lines);
    expect(t.task().history).toHaveLength(history);
    expect(t.goalOf(t.docsId).changedBecause).toBe("the docs moved out");
  });
});

describe("the last unfinished goal is dropped", () => {
  test("nothing is queued for the agent and the finished-task line says what it does not know", async () => {
    const t = await twoGoals({ fix: DONE });
    const before = t.queuedForAgent().length;
    const r = result(await t.drop(t.docsId));
    expect(r.told).toBeUndefined();
    expect(t.task().state).toBe("done");
    expect(t.queuedForAgent()).toHaveLength(before);
    await until(() => t.toLead().includes("is done."), "the finished-task line");
    expect(t.toLead()).toContain("Its last unfinished goal was dropped, and its agent was not told. Its folder may hold changes made for that goal.");
    expect(t.toLead()).not.toContain("still in a turn");
  });

  test("an agent still in a turn is named as such", async () => {
    const t = await twoGoals({ fix: DONE });
    t.midTurn();
    await t.drop(t.docsId);
    await until(() => t.toLead().includes("is done."), "the finished-task line");
    expect(t.toLead()).toContain("The agent is still in a turn.");
    expect(t.queuedForAgent().some((l) => l.text.includes(DROPPED))).toBe(false);
  });

  test("an agent in the project folder has no copy to speak of", async () => {
    const t = await twoGoals({ fix: DONE });
    await mutate((d) => { d.tasks[0]!.noBranch = true; });
    await t.drop(t.docsId);
    await until(() => t.toLead().includes("is done."), "the finished-task line");
    expect(t.toLead()).toContain("its agent was not told.");
    expect(t.toLead()).not.toContain("Its folder may hold");
  });

  test("a task finished by proof says nothing about a drop", async () => {
    const t = await twoGoals({ fix: DONE });
    rig.svc.onWorkerTurnEnd(t.workerId, { stopReason: "end_turn", reportTail: "The docs are written.", at: Date.now() });
    await new Promise((r) => setTimeout(r, 150));
    result(await rig.call(t.id, "mark_goal_done", { goalId: t.docsId, summary: "written", citation: "The docs are written." }));
    await until(() => t.toLead().includes("is done."), "the finished-task line");
    expect(t.toLead()).not.toContain("was dropped");
  });

  test("the finished task's idle agent still gives way when the agent limit is reached", async () => {
    const t = await twoGoals({ fix: DONE });
    await t.drop(t.docsId);
    const next = await draftTask(rig, t.id, 2);
    result(await rig.call(t.id, "start_task", { taskId: next.taskId }).then(async (r) =>
      r.ok ? r : { ok: true, result: await rig.svc.request({ kind: "start_task", taskId: next.taskId } as never, LOCAL) } as never));
    await mutate((d) => {
      const w = d.workers[0]!;
      const busy = { ...d.tasks[0]!, id: "busy", state: "working" as const };
      delete busy.finishedAt;
      d.tasks.push(busy);
      for (let i = 1; i < MAX_WORKERS_PER_LEAD; i++) d.workers.push({ ...w, sessionId: `busy-${i}`, taskId: "busy" });
    });
    result(await rig.call(t.id, "start_worker", { taskId: next.taskId, tool: "claude-code", name: "Next", instruction: "Fix bug 2." }));
    expect(rig.stopped).toContain(t.workerId);
  });

  /** "Docs" is dropped with its line still queued, then the task finishes without another agent turn. */
  const queuedDrop = async () => {
    const t = await twoGoals();
    t.midTurn();
    await t.drop(t.docsId);
    expect(t.queuedForAgent().some((l) => l.text.includes(DROPPED))).toBe(true);
    return t;
  };

  test("a drop line still queued when a second drop finishes the task is taken back and named", async () => {
    const t = await queuedDrop();
    const changelog = randomUUID();
    await mutate((d) => {
      const goals = d.tasks[0]!.goals;
      goals.push({ ...goals[0]!, id: changelog, title: "Changelog", ref: "G3" });
      Object.assign(goals[0]!, DONE);
    });
    await t.drop(changelog);
    expect(t.task().state).toBe("done");
    expect(t.queuedForAgent().some((l) => l.text.includes(DROPPED))).toBe(false);
    await until(() => t.toLead().includes("is done."), "the finished-task line");
    expect(t.toLead()).toContain(
      'Its last unfinished goal was dropped, and its agent was not told. Nor was it told that these goals were dropped: "Docs". Its folder may hold changes made for those goals. The agent is still in a turn.',
    );
  });

  test("a drop line still queued when proof finishes the task is taken back and named", async () => {
    const t = await twoGoals();
    rig.svc.onWorkerTurnEnd(t.workerId, { stopReason: "end_turn", reportTail: "The login works.", at: Date.now() });
    await new Promise((r) => setTimeout(r, 150));
    t.midTurn();
    await t.drop(t.docsId);
    result(await rig.call(t.id, "mark_goal_done", { goalId: t.goalId, summary: "fixed", citation: "The login works." }));
    expect(t.task().state).toBe("done");
    expect(t.queuedForAgent().some((l) => l.text.includes(DROPPED))).toBe(false);
    await until(() => t.toLead().includes("is done."), "the finished-task line");
    expect(t.toLead()).toContain('Its agent was not told that these goals were dropped: "Docs". Its folder may hold');
  });

  test("a drop the agent already read is not reported as unheard", async () => {
    const t = await twoGoals();
    await t.drop(t.docsId);
    await until(() => t.toAgent().some((l) => l.includes(DROPPED)), "the line to the agent");
    await mutate((d) => { d.tasks[0]!.goals.push({ ...d.tasks[0]!.goals[0]!, id: "other", title: "Other", ref: "G3", ...DONE }); });
    await t.drop(t.goalId);
    await until(() => t.toLead().includes("is done."), "the finished-task line");
    expect(t.toLead()).not.toContain("Nor was it told");
  });

  test("with no goal left the task stays working and the result carries the facts", async () => {
    const t = await twoGoals();
    await t.drop(t.docsId);
    t.midTurn();
    const r = result(await t.drop(t.goalId));
    expect(t.task().state).toBe("working");
    expect(r.told).toBeUndefined();
    expect(r.note).toBe("The task has no unfinished goal left, and its agent was not told. Its folder may hold changes made for that goal. The agent is still in a turn.");
  });
});

describe("the user drops a goal in the app", () => {
  test("the Lead hears which goal, and that the agent was told", async () => {
    const t = await twoGoals();
    expect(await t.userDrop(t.docsId)).toEqual({});
    await until(() => t.toLead().includes("dropped goal"), "the event");
    expect(t.toLead()).toContain('The user dropped goal "Docs" from task "Fix login". Antgrid told its agent.');
    await until(() => t.toAgent().some((l) => l.includes("The user dropped a goal")), "the line to the agent");
  });

  test("a refusal is named", async () => {
    const t = await twoGoals();
    await rig.call(t.id, "change_task", { taskId: t.taskId, op: "pause" });
    await t.userDrop(t.docsId);
    await until(() => t.toLead().includes("dropped goal"), "the event");
    expect(t.toLead()).toContain("Antgrid could not tell its agent (TASK_NOT_ACTIVE).");
  });

  test("when the drop finishes the task, the two lines share the facts between them", async () => {
    const t = await twoGoals({ fix: DONE });
    await t.userDrop(t.docsId);
    await until(() => t.toLead().includes("is done."), "the finished-task line");
    expect(t.toLead()).toContain('The user dropped goal "Docs" from task "Fix login".');
    expect(t.toLead().split("was not told")).toHaveLength(2);
    expect(t.toLead().split("may hold changes")).toHaveLength(2);
  });

  test("with no goal left the event carries the facts", async () => {
    const t = await twoGoals();
    await t.drop(t.docsId);
    await t.userDrop(t.goalId);
    await until(() => t.toLead().includes("dropped goal"), "the event");
    expect(t.toLead()).toContain('The user dropped goal "Fix it" from task "Fix login". The task has no unfinished goal left, and its agent was not told. Its folder may hold changes made for that goal.');
  });
});

const REPLACE = { quote: "fix the login bug", proof: { kind: "report" } };

describe("a changed proof reaches the agent", () => {
  const replaced = async (over: object) => {
    const t = await twoGoals();
    result(await rig.call(t.id, "replace_goal", { goalId: t.goalId, userMessageId: t.task().firstMessageId, title: "Fix it", expects: "a video of the login", ...REPLACE, ...over }));
    await until(() => t.toAgent().some((l) => l.includes("changed a goal")), "the line to the agent");
    return { t, line: t.toAgent().find((l) => l.includes("changed a goal"))! };
  };

  test("the same words and title with a new proof say only the proof changed", async () => {
    const { line } = await replaced({});
    expect(line).toContain("Only what your report must show has changed.");
    expect(line).toContain("When you report, show: a video of the login.");
    expect(line).not.toContain("drop work");
    expect(line.split("fix the login bug")).toHaveLength(2);
  });

  test("the same words with a new title name both titles", async () => {
    const { line } = await replaced({ title: "Fix the session bug" });
    expect(line).toContain('It was: "Fix it". It is now: "Fix the session bug".');
    expect(line).toContain("a video of the login");
    expect(line.split("fix the login bug")).toHaveLength(2);
  });

  test("other words keep both quotes and add the proof", async () => {
    const { line } = await replaced({ quote: "run bun test" });
    expect(line).toContain('It was: "fix the login bug". It is now: "run bun test".');
    expect(line).toContain("a video of the login");
  });
});

const WHY = "the login page is served by another app";

describe("because: the orchestrator's own reason for a goal change", () => {
  const add = (t: Awaited<ReturnType<typeof twoGoals>>, extra: object = {}) =>
    rig.call(t.id, "add_goal", {
      taskId: t.taskId, title: "Fix the other app", quote: "fix the login bug", userMessageId: t.task().firstMessageId,
      proof: { kind: "report" }, expects: "the commit", ...extra,
    });
  const history = (t: Awaited<ReturnType<typeof twoGoals>>, kind: string) => t.task().history.findLast((h) => h.kind === kind)!.text;
  const onWire = (t: Awaited<ReturnType<typeof twoGoals>>, goalId: string) =>
    (rig.svc.wire().tasks.find((x) => x.id === t.taskId)!.goals as { id: string; changedBecause?: string }[]).find((g) => g.id === goalId)!;

  test("an added goal keeps it, shows it and tells the agent who added the goal", async () => {
    const t = await twoGoals();
    const goalId = String(result(await add(t, { because: WHY })).goalId);
    expect(t.goalOf(goalId).changedBecause).toBe(WHY);
    expect(onWire(t, goalId).changedBecause).toBe(WHY);
    expect(buildLeadTaskDetail(rig.svc.state(), t.taskId).goals.find((g) => g.id === goalId)!.changedBecause).toBe(WHY);
    expect(history(t, "goal_added")).toBe(`Goal added: Fix the other app, because ${WHY}`);
    await until(() => t.toAgent().some((l) => l.includes("added a goal")), "the line to the agent");
    const line = t.toAgent().find((l) => l.includes("added a goal"))!;
    expect(line).toContain(`The orchestrator added a goal to your task because ${WHY}.`);
    expect(line).toContain('"Fix the other app"');
    expect(line).not.toContain("The user added");
  });

  test("a replacement keeps it on the new goal, a drop on the dropped one", async () => {
    const t = await twoGoals({ fix: { changedBecause: "an earlier finding" } });
    const newId = String(result(await rig.call(t.id, "replace_goal", {
      goalId: t.goalId, userMessageId: t.task().firstMessageId, title: "Fix the session", expects: "the commit", ...REPLACE, because: WHY,
    })).newGoalId);
    expect(t.goalOf(newId).changedBecause).toBe(WHY);
    expect(t.goalOf(t.goalId).changedBecause).toBeUndefined();
    expect(history(t, "goal_replaced")).toContain(WHY);

    result(await t.drop(t.docsId, { because: WHY }));
    expect(t.goalOf(t.docsId).changedBecause).toBe(WHY);
    expect(onWire(t, t.docsId).changedBecause).toBe(WHY);
    expect(history(t, "goal_dropped")).toBe(`Goal dropped: Docs, because ${WHY}`);
    await until(() => t.toAgent().some((l) => l.includes("dropped a goal")), "the line to the agent");
    expect(t.toAgent().some((l) => l.includes(`The orchestrator changed a goal because ${WHY}.`))).toBe(true);
    expect(t.toAgent().some((l) => l.includes(`The orchestrator dropped a goal because ${WHY}.`))).toBe(true);
  });

  test("a goal added for one reason does not keep it as the reason the user dropped it", async () => {
    const t = await twoGoals({ docs: { changedBecause: WHY } });
    await rig.svc.request({ kind: "drop_goal", goalId: t.docsId, because: "forged" } as never, LOCAL);
    expect(t.goalOf(t.docsId).changedBecause).toBeUndefined();
    expect(history(t, "goal_dropped")).toBe("Goal dropped: Docs");
  });

  test("a goal the user reopens after a drop is not shown with the reason it was dropped", async () => {
    const t = await twoGoals();
    await t.drop(t.docsId, { because: WHY });
    await rig.svc.request({ kind: "reopen_goal", goalId: t.docsId } as never, LOCAL);
    expect(t.goalOf(t.docsId)).toMatchObject({ state: "open" });
    expect(t.goalOf(t.docsId).changedBecause).toBeUndefined();
  });

  test("the longest reason stays within the history limit and one over it is refused", async () => {
    const t = await twoGoals();
    result(await add(t, { because: "b".repeat(200) }));
    expect(history(t, "goal_added").length).toBeLessThanOrEqual(200);
    expect(history(t, "goal_added")).toContain(", because bbb");
    expect(code(await add(t, { because: "b".repeat(201) }))).toBe("INVALID_ARGUMENT");
    expect(code(await add(t, { because: "" }))).toBe("INVALID_ARGUMENT");
  });

  test("a blank reason is no reason, so the change reads as the user's", async () => {
    const t = await twoGoals();
    const goalId = String(result(await add(t, { because: " \n " })).goalId);
    expect(t.goalOf(goalId).changedBecause).toBeUndefined();
    await until(() => t.toAgent().some((l) => l.includes("The user added a goal")), "the line to the agent");
  });

  test("a reason that starts with the word because does not say it twice", async () => {
    const t = await twoGoals();
    const goalId = String(result(await add(t, { because: `Because ${WHY}` })).goalId);
    expect(t.goalOf(goalId).changedBecause).toBe(WHY);
    expect(history(t, "goal_added")).toBe(`Goal added: Fix the other app, because ${WHY}`);
  });

  test("it is never a quote or a decision source", async () => {
    const t = await twoGoals();
    result(await add(t, { because: WHY }));
    expect(code(await add(t, { quote: WHY }))).toBe("QUOTE_NOT_FOUND");
    expect(code(await rig.call(t.id, "record_decision", {
      taskId: t.taskId, text: "Leave the login page", quote: WHY, userMessageId: t.task().firstMessageId,
    }))).toBe("QUOTE_NOT_FOUND");
    expect(rig.svc.state().userMessages.some((m) => m.text.includes(WHY))).toBe(false);
  });
});
