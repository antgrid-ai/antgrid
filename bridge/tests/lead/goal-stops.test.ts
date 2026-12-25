import { afterEach, describe, expect, test } from "bun:test";
import { randomUUID } from "node:crypto";
import { MAX_LINE_CHARS } from "../../src/safety/reply-shape";
import { LEAD_TOOL_SPECS, LeadGoalSchema, LeadStoreStateSchema, STALL_TURN_ENDS, TITLE_MAX, type LeadGoal, type LeadStoreState } from "../../src/lead/contracts";
import { draftDigest } from "../../src/lead/draft-digest";
import { lostStops } from "../../src/lead/commands/tasks";
import type { LeadCtx } from "../../src/lead/service";
import { holdsSlot } from "../../src/lead/slots";
import { stopAhead, stopAt, stopPlan } from "../../src/lead/stops";
import {
  renderAtStop,
  renderGoalAdded,
  renderGoalDropped,
  renderGoalReplaced,
  renderStopHolds,
  renderStopPassed,
  renderStopRemoved,
  renderStopSet,
  renderWorkerGoals,
} from "../../src/lead/templates";
import { buildLeadTaskDetail } from "../../src/lead/wire";
import { LOCAL, draftTask, makeRig, openLeadRow, provenTask, until, type Rig } from "./support";
import { goal as makeGoal, store, task as makeTask } from "./wire-fixtures";

let rig: Rig;
afterEach(() => rig?.cleanup());

const code = (r: { ok: boolean; error?: { code: string } }) => (r.ok ? "ok" : r.error?.code);
const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;
const mutate = (fn: (d: LeadStoreState) => void) => ctxOf().mutate(fn);
const result = (r: { ok: boolean }) => {
  if (!r.ok) throw new Error(JSON.stringify(r));
  return (r as unknown as { result: Record<string, any> }).result;
};
const say = async (text: string): Promise<string> => {
  // Messages and stops are compared by time, so each message gets a millisecond of its own.
  await Bun.sleep(3);
  const id = String((await rig.svc.request({ kind: "say", text } as never, LOCAL)).messageId);
  await Bun.sleep(3);
  return id;
};

type Stop = NonNullable<LeadGoal["stop"]>;
const REPORT = { kind: "report" } as const;
const HARD = "run mkfs.ext4 /dev/sda1 now";
const ASKED = "fix the login bug and run bun test";

/** A started task with one agent and the goals Find, Build and Docs, with a stop after Find. */
async function threeGoals(kind: Stop["kind"] | undefined, over: { find?: Partial<LeadGoal>; build?: Partial<LeadGoal>; docs?: Partial<LeadGoal> } = {}) {
  rig = makeRig();
  const t = await provenTask(rig, { merge: false });
  const [buildId, docsId] = [randomUUID(), randomUUID()];
  await mutate((d) => {
    const goals = d.tasks[0]!.goals;
    const first = goals[0]!;
    goals.push(
      { ...first, id: buildId, title: "Build", ref: "G2", state: "active", dependsOn: [], ...over.build },
      { ...first, id: docsId, title: "Docs", ref: "G3", state: "active", dependsOn: [], ...over.docs },
    );
    Object.assign(first, { title: "Find", ref: "G1", ...(kind ? { stop: { kind, setAt: Date.now() } } : {}), ...over.find });
  });
  await Bun.sleep(3);
  const goalOf = (id: string) => t.task().goals.find((g) => g.id === id)!;
  const toAgent = () => rig.injected.filter((l) => l.sessionId === t.workerId).map((l) => l.text);
  const heard = async (part: string) => {
    await until(() => toAgent().some((l) => l.includes(part)), `the agent to hear: ${part}`);
    return toAgent().find((l) => l.includes(part))!;
  };
  const report = (text: string) => rig.svc.onWorkerTurnEnd(t.workerId, { stopReason: "end_turn", reportTail: text, at: Date.now() });
  const finish = async (goalId: string) => {
    const cited = "bun test passed at commit abc1234 with exit 0";
    await report(`Done: ${cited}.`);
    return result(await rig.call(t.id, "mark_goal_done", { goalId, summary: "Checked", citation: cited }));
  };
  const change = (args: object) => rig.call(t.id, "change_task", { taskId: t.taskId, ...args });
  const setStop = (goalId: string, stop: string | null, extra: object = {}) => change({ op: "set_stop", goalId, stop, ...extra });
  const send = (extra: object, text = "Build it now.") => rig.call(t.id, "send_to_worker", { workerId: t.workerId, text, ...extra });
  return { ...t, findId: t.goalId, buildId, docsId, goalOf, toAgent, heard, finish, report, change, setStop, send };
}

const DONE = { state: "done", doneAt: 1 } as const;

describe("where a task stops", () => {
  const g = (id: string, over: Partial<LeadGoal> = {}): LeadGoal => makeGoal({ id, title: id, state: "active", ...over }) as LeadGoal;
  const stop = (kind: Stop["kind"], over: Partial<Stop> = {}) => ({ stop: { kind, setAt: 1, ...over } });
  const at = (goals: LeadGoal[]) => stopAt({ goals, state: "working" })?.id;
  const after = (goals: LeadGoal[]) => Object.fromEntries(stopPlan(goals).after);

  test("a task is at the first unpassed stop whose goals are all done while work follows", () => {
    expect(at([g("a", { ...DONE, ...stop("check") }), g("b")])).toBe("a");
    expect(at([g("a", stop("check")), g("b")])).toBeUndefined();
    expect(at([g("a", { ...DONE, ...stop("check", { passedAt: 2 }) }), g("b")])).toBeUndefined();
    expect(at([g("a", { state: "dropped", ...stop("check") }), g("b")])).toBeUndefined();
    expect(at([g("x"), g("a", { ...DONE, ...stop("check") }), g("b")])).toBeUndefined();
    expect(at([g("x", { state: "dropped" }), g("a", { ...DONE, ...stop("user") }), g("b")])).toBe("a");
    expect(at([g("a", { ...DONE, ...stop("check") }), g("b", { ...DONE, ...stop("user") }), g("c")])).toBe("a");
    expect(stopAt({ goals: [g("a", { ...DONE, ...stop("user") }), g("b")], state: "cancelled" })).toBeUndefined();
  });

  test("a stop on the last goal holds nothing until a goal is added after it", () => {
    const last = g("a", { ...DONE, ...stop("user") });
    expect(at([last])).toBeUndefined();
    expect(at([last, g("b", { state: "dropped" })])).toBeUndefined();
    expect(at([last, g("b")])).toBe("a");
    expect(after([g("a", stop("user"))])).toEqual({});
  });

  test("the agent is told to stop only where unfinished work follows", () => {
    expect(after([g("a", stop("check")), g("b", stop("user"))])).toEqual({ a: "check" });
    // A stop on a goal that is done already falls on the unfinished goal before it, and the user's outranks a check.
    expect(after([g("a", stop("check")), g("b", { ...DONE, ...stop("user") }), g("c")])).toEqual({ a: "user" });
  });
});

test("the stop ahead of an agent is the one it is at, or the first it has still to reach", () => {
  const g = (id: string, over: Partial<LeadGoal> = {}): LeadGoal => makeGoal({ id, title: id, state: "active", ...over }) as LeadGoal;
  const stop = { kind: "check", setAt: 1 } as const;
  const ahead = (goals: LeadGoal[]) => stopAhead(goals)?.goal.id;
  expect(ahead([g("a", { ...DONE, stop }), g("b")])).toBe("a");
  expect(ahead([g("a"), g("b", { stop }), g("c")])).toBe("b");
  expect(ahead([g("a"), g("b", { stop })])).toBeUndefined();
  expect(ahead([g("a", { ...DONE, stop: { ...stop, passedAt: 2 } }), g("b")])).toBeUndefined();
});

describe("what the agent reads", () => {
  const base = { ref: "G1", title: "Find", quote: "find out", expects: "the cause" };
  const INTRO = "Work through these in order. Plan for all of them, but where a goal says stop, end your turn after it and start nothing later until you are told to go on.";

  test("the goals carry the stop, what they need first, and the intro only when there is a stop", () => {
    expect(renderWorkerGoals([base])).not.toContain("in order");
    expect(renderWorkerGoals([{ ...base, stop: "check" }, { ...base, ref: "G2", needs: ["G1"] }]).split("\n")).toEqual([
      INTRO,
      expect.stringMatching(/the cause\. Stop after this goal\.$/),
      expect.stringMatching(/the cause\. Needs G1 first\.$/),
    ]);
    const user = renderWorkerGoals([{ ...base, stop: "user", needs: ["G2", "G3"] }]);
    expect(user).toEndWith("Needs G2 and G3 first. Stop after this goal until the user agrees.");
  });

  test("an agent that joins at a stop is told which one and to start nothing", () => {
    const check = renderWorkerGoals([base], undefined, 300, { title: "Look", kind: "check" });
    expect(check).toStartWith('The task is at a stop after the goal "Look", which is done. Start none of the goals below until you are told to go on.\n');
    const user = renderWorkerGoals([base], undefined, 300, { title: "Look", kind: "user" });
    expect(user).toContain("which is done. The user has to agree before the work goes on. Start none");
  });

  test("an added goal says what it waits behind and its own stop", () => {
    const add = { title: "Docs", quote: "write docs", expects: "the page" };
    expect(renderGoalAdded(add)).not.toContain("stop");
    expect(renderGoalAdded({ ...add, behind: "Find" })).toContain(
      'It is yours. It comes after the stop after the goal "Find", so do not start it until you are told to go on. ',
    );
    expect(renderGoalAdded({ ...add, stop: "check" })).toContain("It is yours. Stop after this goal. ");
    expect(renderGoalAdded({ ...add, behind: "Find", stop: "user" })).toContain("told to go on. Stop after this goal until the user agrees. ");
  });

  test("a replaced goal says the stop it keeps in every form of the line", () => {
    const old = { title: "Find", quote: "find out" };
    for (const now of [{ title: "Find", quote: "find the cause" }, { title: "Look", quote: "look here" }, { title: "Look", quote: "find out" }, { title: "Find", quote: "find out" }]) {
      const line = renderGoalReplaced({ old, ...now, expects: "the cause", stop: "user", behind: "Plan" });
      expect(line).toMatch(/(The new goal|It) comes after the stop after the goal "Plan", so do not start it until you are told to go on\. Stop after this goal until the user agrees\./);
      expect(line).not.toContain("  ");
      expect(line).not.toContain("Work to the new goal");
      expect(renderGoalReplaced({ old, ...now, expects: "the cause" })).not.toContain("stop after");
    }
  });

  test("a stop set, removed, passed or dropped", () => {
    expect(renderStopSet({ title: "Find", kind: "check", done: false })).toBe(
      'Stop after the goal "Find": when it is finished, end your turn and start nothing later until you are told to go on.',
    );
    expect(renderStopSet({ title: "Find", kind: "user", done: false })).toContain('Stop after the goal "Find" until the user agrees: when');
    expect(renderStopSet({ title: "Find", kind: "check", done: true })).toBe(
      'The goal "Find" is done, and the work now stops there: end your turn and start nothing later until you are told to go on.',
    );
    expect(renderStopSet({ title: "Find", kind: "user", done: true })).toContain("stops there until the user agrees: end");
    expect(renderStopSet({ title: "Find", kind: "user", done: true, earlierLeft: true })).toBe(
      'Stop after the goals up to "Find" until the user agrees: when they are all finished, end your turn and start nothing later until you are told to go on.',
    );
    expect(renderStopRemoved({ title: "Find", goOn: false })).toBe('There is no longer a stop after the goal "Find". Do not wait there.');
    expect(renderStopRemoved({ title: "Find", goOn: true })).toEndWith("Go on with the next goal.");
    expect(renderStopPassed("Find")).toBe('You may go on past the stop after the goal "Find".');
    expect(renderGoalDropped({ title: "Find", quote: "q", stopGone: true })).toContain("Stop work on it. There is no longer a stop there. ");
    expect(renderGoalDropped({ title: "Find", quote: "q" })).not.toContain("no longer");
  });

  test("the Lead is told what passes each kind of stop", () => {
    expect(renderAtStop({ goalId: "g1", title: "Find", kind: "check" })).toBe(
      'The task is at a stop after goal g1 "Find". It waits for you: when the report holds up, call send_to_worker with pastStop set to that goal id.',
    );
    expect(renderAtStop({ goalId: "g1", title: "Find", kind: "user" })).toContain(
      "in words from after it was set; a go-ahead for an earlier stop counts only if it covers this one too. If they have not given it, ask them with ask_user on this task. Then call send_to_worker with pastStop",
    );
  });
});

describe("passing a stop", () => {
  test("reaching a check stop is told to the Lead, and pastStop lets the agent go on", async () => {
    const t = await threeGoals("check");
    expect((await t.finish(t.findId)).note).toBe(renderAtStop({ goalId: t.findId, title: "Find", kind: "check" }));
    expect(result(await t.send({ pastStop: t.findId }))).toEqual({ status: "queued" });
    const line = await t.heard("You may go on");
    expect(line).toContain('You may go on past the stop after the goal "Find".\n\nBuild it now.');
    expect(t.goalOf(t.findId).stop).toEqual({ kind: "check", setAt: expect.any(Number), passedAt: expect.any(Number) });
    expect(stopAt(t.task())).toBeUndefined();
    expect(code(await t.send({ pastStop: t.findId }))).toBe("INVALID_ARGUMENT");
  });

  test("a decision recorded at a stop does not read as the go-ahead, and what waits with the go-ahead comes in one message", async () => {
    const t = await threeGoals("user");
    await t.finish(t.findId);
    const decide = async (quote: string) =>
      result(await rig.call(t.id, "record_decision", { taskId: t.taskId, scope: "task", text: quote, quote, userMessageId: await say(quote) }));
    const holds = renderStopHolds({ title: "Find", kind: "user" });
    await decide("keep the old column");
    expect(await t.heard("keep the old column")).toEndWith(holds);

    rig.deliverable = new Set();
    const before = t.toAgent().length;
    await decide("split names on the first word");
    const yes = await say("yes, go on and build it");
    result(await t.send({ pastStop: t.findId, userMessageId: yes, quote: "go on and build it" }));
    rig.deliverable = "all";
    rig.svc.drainOutbox();
    const together = t.toAgent().slice(before);
    expect(together).toHaveLength(1);
    expect(together[0]!.indexOf("split names on the first word")).toBeLessThan(together[0]!.indexOf("You may go on past the stop"));
    expect(together[0]).not.toContain(holds);

    await decide("use tabs in the docs");
    expect(await t.heard("use tabs in the docs")).not.toContain("still holds");
  });

  test("a goal of another task, or one with no stop, is refused and nothing is sent", async () => {
    const t = await threeGoals("check");
    const sent = t.toAgent().length;
    expect(code(await t.send({ pastStop: randomUUID() }))).toBe("UNKNOWN_GOAL");
    expect(code(await t.send({ pastStop: t.buildId }))).toBe("INVALID_ARGUMENT");
    expect(t.toAgent()).toHaveLength(sent);
  });

  test("a user stop needs words from after it was set", async () => {
    const asked = "ask me before you build";
    const t = await threeGoals(undefined);
    const askedId = await say(`please ${asked}`);
    result(await t.setStop(t.findId, "user"));
    await t.finish(t.findId);
    const none = await t.send({ pastStop: t.findId });
    expect(code(none)).toBe("NOT_ASKED");
    expect(!none.ok && none.error.message).toContain("Ask them with ask_user");
    expect(code(await t.send({ pastStop: t.findId, userMessageId: askedId, quote: asked }))).toBe("NOT_ASKED");
    const later = await say("looks right, go ahead and build");
    expect(code(await t.send({ pastStop: t.findId, userMessageId: later, quote: "words nobody wrote" }))).toBe("QUOTE_NOT_FOUND");
    expect(t.goalOf(t.findId).stop!.passedAt).toBeUndefined();
    expect(t.toAgent().some((l) => l.includes("You may go on"))).toBe(false);
    result(await t.send({ pastStop: t.findId, userMessageId: later, quote: "go ahead and build" }));
    expect(t.goalOf(t.findId).stop).toMatchObject({ kind: "user", passedAt: expect.any(Number), sourceMessageId: later });
  });

  test("the option the user picks on a card is such a message", async () => {
    const t = await threeGoals("user");
    await t.finish(t.findId);
    const about = rig.svc.state().userMessages[0]!.id;
    const asked = result(await rig.call(t.id, "ask_user", {
      taskId: t.taskId, aboutMessageIds: [about], questions: [{ text: "Build it?", options: [{ label: "Build it now" }, { label: "Stop here" }] }],
    }));
    await Bun.sleep(3);
    await rig.svc.request({ kind: "answer_needs_you", needsYouId: asked.needsYouId, choice: "answer", answers: [{ questionId: "q1", optionId: "a" }] } as never, LOCAL);
    const answer = rig.svc.state().needsYou.find((n) => n.id === asked.needsYouId)!.ask!.answerMessageIds![0]!;
    result(await t.send({ pastStop: t.findId, userMessageId: answer, quote: "Build it now" }));
    expect(t.goalOf(t.findId).stop!.sourceMessageId).toBe(answer);
  });

  test("a reply too short to quote from still counts when it is all the user said", async () => {
    const t = await threeGoals("user", { find: DONE });
    const longer = await say("ok but not yet");
    expect(code(await t.send({ pastStop: t.findId, userMessageId: longer, quote: "ok" }))).toBe("QUOTE_NOT_FOUND");
    const short = await say("OK");
    result(await t.send({ pastStop: t.findId, userMessageId: short, quote: "ok" }));
    expect(t.goalOf(t.findId).stop!.sourceMessageId).toBe(short);
  });

  test("a message that is refused leaves the stop, and one held for approval passes it", async () => {
    const t = await threeGoals("check", { find: DONE });
    rig.deliverable = new Set();
    let full = await t.send({});
    for (let i = 0; i < 20 && full.ok; i++) full = await t.send({});
    expect(code(await t.send({ pastStop: t.findId }))).toBe("QUEUE_FULL");
    expect(t.goalOf(t.findId).stop!.passedAt).toBeUndefined();
    // The longest message still fits with the stop's sentence before it.
    const longest = `${HARD}\n`.padEnd(MAX_LINE_CHARS, "x");
    await mutate((d) => { d.tasks[0]!.goals[0]!.title = "T".repeat(TITLE_MAX); });
    expect(result(await t.send({ pastStop: t.findId }, longest)).status).toBe("held_for_approval");
    expect(LeadStoreStateSchema.safeParse(rig.svc.state()).error).toBeUndefined();
    expect(t.goalOf(t.findId).stop!.passedAt).toBeNumber();
  });

  test("passing one stop names the next one the task is at", async () => {
    const t = await threeGoals("check", { find: DONE, build: { ...DONE, stop: { kind: "user", setAt: 1 } } });
    expect(result(await t.send({ pastStop: t.findId })).note).toBe(renderAtStop({ goalId: t.buildId, title: "Build", kind: "user" }));
  });
});

describe("setting a stop", () => {
  test("a running agent is told, and the same stop twice tells nobody", async () => {
    const t = await threeGoals(undefined);
    expect(result(await t.setStop(t.findId, "check"))).toEqual({ told: [{ workerId: t.workerId, status: "queued" }] });
    await t.heard('Stop after the goal "Find": when it is finished');
    const set = t.goalOf(t.findId).stop!;
    expect(result(await t.setStop(t.findId, "check"))).toEqual({ told: [] });
    expect(t.goalOf(t.findId).stop).toEqual(set);
    result(await t.setStop(t.findId, null));
    await t.heard('There is no longer a stop after the goal "Find". Do not wait there.');
    expect(t.goalOf(t.findId).stop).toBeUndefined();
  });

  test("a done goal takes one only while work follows, and removing it lets the agent go on", async () => {
    const t = await threeGoals(undefined, { find: DONE });
    expect(result(await t.setStop(t.findId, "check")).note).toContain("at a stop after goal");
    await t.heard('The goal "Find" is done, and the work now stops there');
    result(await t.setStop(t.findId, null));
    await t.heard("Go on with the next goal.");
    await mutate((d) => { for (const g of d.tasks[0]!.goals.slice(1)) Object.assign(g, DONE); });
    expect(code(await t.setStop(t.docsId, "check"))).toBe("GOAL_FINISHED");
  });

  test("a done goal behind an unfinished one does not end the turn of the agent working on that one", async () => {
    const t = await threeGoals(undefined, { build: DONE });
    expect(result(await t.setStop(t.buildId, "check")).note).toBeUndefined();
    expect(await t.heard('up to "Build"')).toContain("when they are all finished, end your turn");
  });

  test("a stop line the agent never read is taken back when the task finishes", async () => {
    const t = await threeGoals(undefined, { find: DONE, build: DONE });
    rig.deliverable = new Set();
    result(await t.setStop(t.docsId, "check"));
    const waiting = () => ctxOf().outbox.lines.filter((l) => l.sessionId === t.workerId);
    expect(waiting()).toHaveLength(1);
    await t.finish(t.docsId);
    expect(t.task().state).toBe("done");
    expect(waiting()).toEqual([]);
  });

  test("a dropped goal and a finished or cancelled task take none", async () => {
    const t = await threeGoals(undefined, { build: { state: "dropped" } });
    expect(code(await t.setStop(t.buildId, "check"))).toBe("GOAL_FINISHED");
    expect(code(await t.setStop(randomUUID(), "check"))).toBe("UNKNOWN_GOAL");
    for (const state of ["done", "cancelled"] as const) {
      await mutate((d) => { d.tasks[0]!.state = state; });
      expect((await t.setStop(t.docsId, "check")).ok).toBe(false);
    }
    expect(t.task().goals.every((g) => g.stop === undefined)).toBe(true);
  });

  test("weakening or removing a user stop needs later words, strengthening a check does not", async () => {
    const t = await threeGoals("check");
    const early = await say("ask me first before building");
    result(await t.setStop(t.findId, "user"));
    for (const stop of ["check", null]) {
      expect(code(await t.setStop(t.findId, stop))).toBe("NOT_ASKED");
      expect(code(await t.setStop(t.findId, stop, { userMessageId: early, quote: "ask me first" }))).toBe("NOT_ASKED");
    }
    const later = await say("no need to ask me any more");
    result(await t.setStop(t.findId, "check", { userMessageId: later, quote: "no need to ask me" }));
    expect(t.goalOf(t.findId).stop!.kind).toBe("check");
    result(await t.setStop(t.findId, null));
  });

  test("a draft takes a stop with nobody told, and a confirmed to-do item does not", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const { taskId } = await draftTask(rig, id);
    const goalId = rig.svc.state().tasks[0]!.goals[0]!.id;
    const set = () => rig.call(id, "change_task", { taskId, op: "set_stop", goalId, stop: "check" });
    expect(result(await set())).toEqual({ told: [] });
    await mutate((d) => { d.tasks[0]!.todos = { source: "user", confirmed: { at: 1, by: "panel", okMessageId: "m" }, handPlaced: false, changes: [] } as never; });
    expect(code(await set())).toBe("ITEM_CONFIRMED");
  });
});

describe("dropping, replacing and adding goals around a stop", () => {
  test("the Lead drops a goal with a user stop only with later words; the user just drops it", async () => {
    const t = await threeGoals("user");
    const drop = (extra: object = {}) => t.change({ op: "drop_goal", goalId: t.findId, ...extra });
    const early = rig.svc.state().userMessages[0]!.id;
    expect(code(await drop())).toBe("NOT_ASKED");
    expect(code(await drop({ userMessageId: early, quote: ASKED }))).toBe("NOT_ASKED");
    expect(t.goalOf(t.findId).state).toBe("active");
    const later = await say("skip the finding part");
    result(await drop({ userMessageId: later, quote: "skip the finding" }));
    expect(t.goalOf(t.findId).state).toBe("dropped");
    await t.heard("There is no longer a stop there.");
    rig.cleanup();

    const u = await threeGoals("user");
    await rig.svc.request({ kind: "drop_goal", goalId: u.findId } as never, LOCAL);
    expect(u.goalOf(u.findId).state).toBe("dropped");
  });

  test("a check stop, a passed one and one with nothing behind it need no words to drop", async () => {
    for (const over of [{ stop: { kind: "check", setAt: 1 } }, { stop: { kind: "user", setAt: 1, passedAt: 2 } }] as const) {
      const t = await threeGoals(undefined, { find: over });
      result(await t.change({ op: "drop_goal", goalId: t.findId }));
      rig.cleanup();
    }
    const t = await threeGoals(undefined, { docs: { stop: { kind: "user", setAt: 1 } } });
    result(await t.change({ op: "drop_goal", goalId: t.docsId }));
  });

  test("dropping the work behind a user stop first does not make the stop free to drop", async () => {
    const t = await threeGoals("user");
    for (const goalId of [t.buildId, t.docsId]) result(await t.change({ op: "drop_goal", goalId }));
    const drop = (extra: object = {}) => t.change({ op: "drop_goal", goalId: t.findId, ...extra });
    expect(code(await drop())).toBe("NOT_ASKED");
    const added = result(await rig.call(t.id, "add_goal", {
      taskId: t.taskId, title: "Build again", quote: "run bun test", userMessageId: rig.svc.state().userMessages[0]!.id, proof: REPORT, expects: "the output",
    }));
    expect(stopPlan(t.task().goals).after.get(t.findId)).toBe("user");
    result(await t.change({ op: "drop_goal", goalId: added.goalId }));
    const later = await say("forget the finding part too");
    result(await drop({ userMessageId: later, quote: "forget the finding" }));
    expect(t.goalOf(t.findId).state).toBe("dropped");
  });

  test("a rewrite may leave a user stop on the last goal once the work behind it was dropped, but not lose it", () => {
    const g = (id: string, over: Partial<LeadGoal>): LeadGoal => makeGoal({ id, title: id, state: "open", ...over }) as LeadGoal;
    const old = [g("find", { stop: { kind: "user", setAt: 7 } }), g("build", { state: "dropped" })];
    expect(lostStops(old, [[{ stop: "user" }]])).toBeUndefined();
    expect(lostStops(old, [[{}, {}]])?.userSetAt).toBe(7);
    // The goal that takes a replaced one's place carries the work, so the old one behind a stop counts for nothing.
    const replaced = [g("build", { state: "dropped", replacedBy: "find" }), g("find", { stop: { kind: "user", setAt: 7 } })];
    expect(lostStops(replaced, [[{}]])?.userSetAt).toBeUndefined();
  });

  test("dropping the goal before a stop that is reached tells the Lead", async () => {
    const t = await threeGoals(undefined, { build: { ...DONE, stop: { kind: "check", setAt: 1 } } });
    expect(result(await t.change({ op: "drop_goal", goalId: t.findId })).note).toContain(`at a stop after goal ${t.buildId}`);
  });

  const replace = (t: Awaited<ReturnType<typeof threeGoals>>, goalId: string, title = "Find more") =>
    rig.call(t.id, "replace_goal", {
      goalId, title, quote: "fix the login bug", userMessageId: rig.svc.state().userMessages[0]!.id, proof: REPORT, expects: "the cause",
    });

  test("a replacement takes the old goal's place and keeps its stop, unpassed", async () => {
    const t = await threeGoals("user");
    const setAt = t.goalOf(t.findId).stop!.setAt;
    const made = String(result(await replace(t, t.findId)).newGoalId);
    expect(t.task().goals.map((g) => g.id)).toEqual([t.findId, made, t.buildId, t.docsId]);
    expect(t.goalOf(made).stop).toEqual({ kind: "user", setAt });
    expect(t.goalOf(t.findId).stop).toBeUndefined();
    await t.heard("Stop after this goal until the user agrees.");
    // The words that asked for the stop still cannot pass it.
    expect(code(await t.send({ pastStop: made, userMessageId: rig.svc.state().userMessages[0]!.id, quote: ASKED }))).toBe("NOT_ASKED");
  });

  test("a replaced goal whose stop was passed stops again, from the time it was passed", async () => {
    const t = await threeGoals(undefined, { find: { stop: { kind: "user", setAt: 5, passedAt: 9 } } });
    const made = String(result(await replace(t, t.findId)).newGoalId);
    expect(t.goalOf(made).stop).toEqual({ kind: "user", setAt: 9 });
  });

  test("a goal replaced or added behind a stop is told to wait for it", async () => {
    const t = await threeGoals("check");
    result(await replace(t, t.buildId, "Build more"));
    expect(await t.heard("Build more")).toContain('The new goal comes after the stop after the goal "Find"');
    const added = result(await rig.call(t.id, "add_goal", {
      taskId: t.taskId, title: "Extra", quote: "run bun test", userMessageId: rig.svc.state().userMessages[0]!.id,
      proof: REPORT, expects: "the output", stop: "user",
    }));
    expect(t.goalOf(added.goalId).stop).toMatchObject({ kind: "user" });
    const line = await t.heard("until the user agrees");
    expect(line).toContain('so do not start it until you are told to go on. Stop after this goal until the user agrees.');
  });

  test("a goal the user adds behind a stop waits too", async () => {
    const t = await threeGoals("check", { find: DONE });
    const m = await say("also write a changelog entry");
    await rig.svc.request({ kind: "add_goal", taskId: t.taskId, userMessageId: m, text: "write a changelog entry" } as never, LOCAL);
    expect(await t.heard("changelog")).toContain('It comes after the stop after the goal "Find"');
  });

  test("work added to a finished task behind its last stop is at that stop", async () => {
    const t = await threeGoals(undefined, { build: DONE, docs: { ...DONE, stop: { kind: "user", setAt: 1 } } });
    await t.finish(t.findId);
    expect(t.task().state).toBe("done");
    const added = result(await rig.call(t.id, "add_goal", {
      taskId: t.taskId, title: "Extra", quote: "run bun test", userMessageId: rig.svc.state().userMessages[0]!.id, proof: REPORT, expects: "the output",
    }));
    expect(added.reopened).toBe(true);
    expect(added.note).toContain(`at a stop after goal ${t.docsId}`);
  });
});

describe("a fresh agent", () => {
  const firstTo = (sessionId: string) => rig.injected.find((l) => l.kind === "lead-instruction" && l.sessionId === sessionId)!.text;
  async function fresh(t: Awaited<ReturnType<typeof threeGoals>>): Promise<string> {
    result(await rig.call(t.id, "stop_worker", { workerId: t.workerId }));
    return firstTo(String(result(await rig.call(t.id, "restart_worker", { workerId: t.workerId, fresh: true })).workerId));
  }

  test("at a stop it is told where, and to start nothing", async () => {
    const t = await threeGoals("user", { find: DONE });
    const text = await fresh(t);
    expect(text).toContain('The task is at a stop after the goal "Find", which is done. The user has to agree');
    expect(text).not.toContain("Work through these in order");
  });

  test("before a stop it gets the intro, the stop and what each goal needs", async () => {
    const t = await threeGoals("check");
    await mutate((d) => { d.tasks[0]!.goals[1]!.dependsOn = [t.findId]; });
    const text = await fresh(t);
    expect(text).toContain("Work through these in order.");
    expect(text).toContain("Stop after this goal.");
    expect(text).toContain("Needs G1 first.");
    expect(text).not.toContain("is at a stop");
  });
});

test("the stop texts count towards the first message, and long quotes make room for them", async () => {
  const words = "keep every setting where it is today ".repeat(13).trim();
  const over = { quote: words, expects: "E".repeat(300), stop: { kind: "user", setAt: 1 } } as const;
  const t = await threeGoals(undefined, { find: over, build: over, docs: over });
  await mutate((d) => { d.tasks[0]!.goals.forEach((g, i, all) => { g.dependsOn = i > 0 ? [all[i - 1]!.id] : []; }); });
  result(await rig.call(t.id, "stop_worker", { workerId: t.workerId }));
  const again = result(await rig.call(t.id, "restart_worker", { workerId: t.workerId, fresh: true }));
  const text = rig.injected.find((l) => l.kind === "lead-instruction" && l.sessionId === again.workerId)!.text;
  const body = text.slice(text.indexOf("You are working on one part"), text.indexOf("\n----- END INSTRUCTION"));
  expect(body.length).toBeLessThanOrEqual(MAX_LINE_CHARS);
  expect(body).toContain("Work through these in order.");
  expect(body.match(/Stop after this goal until the user agrees\./g)).toHaveLength(2);
  expect(body).toContain("Needs G2 first.");
  expect(body).not.toContain(words.slice(0, 290));
});

test("a first message no cut can make fit keeps the user's words", async () => {
  const t = await threeGoals(undefined);
  await mutate((d) => { d.tasks[0]!.goals.forEach((g) => { g.expects = "E".repeat(300); }); });
  result(await rig.call(t.id, "stop_worker", { workerId: t.workerId }));
  await mutate((d) => { d.workers[0]!.gone = true; });
  const made = result(await rig.call(t.id, "start_worker", { taskId: t.taskId, tool: "claude-code", name: "again", instruction: "I".repeat(3_800) }));
  const text = rig.injected.find((l) => l.kind === "lead-instruction" && l.sessionId === made.workerId)!.text;
  expect(text.length).toBeGreaterThan(MAX_LINE_CHARS);
  expect(text).toContain("The user's words: \"");
});

describe("what the Lead reads", () => {
  test("get_state and get_task show the stop, passed or not, and where the task is", async () => {
    const t = await threeGoals("user", { find: DONE, build: { stop: { kind: "check", setAt: 1, passedAt: 2 } } });
    const text = JSON.stringify(result(await rig.call(t.id, "get_state", { taskIds: [t.taskId] })));
    expect(text).toContain('"stop":{"kind":"user"}');
    expect(text).toContain('"stop":{"kind":"check","passed":true}');
    expect(text).toContain(`"atStop":{"goalId":"${t.findId}","kind":"user"}`);
    const detail = buildLeadTaskDetail(rig.svc.state(), t.taskId) as { goals: { stop?: object }[] };
    expect(detail.goals[1]!.stop).toEqual({ kind: "check", setAt: 1, passedAt: 2 });
    const wire = rig.svc.wire()!.tasks.find((x) => x.id === t.taskId) as { goals: { id: string; stop?: object }[] };
    expect(wire.goals.map((g) => g.stop)).toEqual([{ kind: "user" }, { kind: "check", passed: true }, undefined]);
  });

  test("the STATE block marks the goal and the stop the task is at", async () => {
    const t = await threeGoals("check");
    await t.report("Looking into it.");
    const blocks = () => rig.injected.filter((l) => l.sessionId === t.id).map((l) => l.text).join("\n");
    await until(() => blocks().includes("stop after: check"), "the stop in the STATE block");
    expect(blocks()).not.toContain("At a stop after goal");
    await t.finish(t.findId);
    await t.report("Waiting.");
    await until(() => blocks().includes(`At a stop after goal ${t.findId}: Find (waits for you`), "the stop the task is at");
  });

  test("a cancelled task is at no stop", async () => {
    const t = await threeGoals("user", { find: DONE });
    await rig.svc.request({ kind: "cancel_task", taskId: t.taskId, confirmed: true } as never, LOCAL);
    expect(t.task().state).toBe("cancelled");
    expect(JSON.stringify(result(await rig.call(t.id, "get_state", { taskIds: [t.taskId] })))).not.toContain("atStop");
  });

  test("reaching a stop, and the user's answer there, each start a new idle period", async () => {
    const t = await threeGoals("user");
    const told = () => ctxOf().idleTold.has(t.taskId);
    ctxOf().idleTold.add(t.taskId);
    await t.finish(t.findId);
    expect(told()).toBe(false);
    const about = rig.svc.state().userMessages[0]!.id;
    const card = result(await rig.call(t.id, "ask_user", { taskId: t.taskId, aboutMessageIds: [about], questions: [{ text: "Go on?", options: [{ label: "Go on" }, { label: "Wait" }] }] })).needsYouId;
    ctxOf().idleTold.add(t.taskId);
    await rig.svc.request({ kind: "answer_needs_you", needsYouId: card, choice: "answer", answers: [{ questionId: "q1", optionId: "a" }] } as never, LOCAL);
    expect(told()).toBe(false);
    rig.cleanup();

    const u = await threeGoals(undefined, { build: { ...DONE, stop: { kind: "check", setAt: 1 } } });
    ctxOf().idleTold.add(u.taskId);
    result(await u.change({ op: "drop_goal", goalId: u.findId }));
    expect(ctxOf().idleTold.has(u.taskId)).toBe(false);
  });

  test("turns at a stop never count as no progress", async () => {
    const stall = async (find: Partial<LeadGoal>) => {
      const t = await threeGoals("check", { find });
      for (let i = 0; i <= STALL_TURN_ENDS; i++) {
        const at = Date.now();
        rig.svc.onWorkerTurnEnd(t.workerId, { stopReason: "end_turn", reportTail: "Still the same.", at });
        await until(() => rig.svc.state().workers[0]!.lastReportAt === at, "the turn");
        await Bun.sleep(3);
      }
      const n = Math.max(t.task().stall.noProgressTurnEnds, t.task().stall.toldAt ?? 0);
      rig.cleanup();
      return n;
    };
    expect(await stall(DONE)).toBe(0);
    expect(await stall({})).toBeGreaterThan(0);
  });
});

describe("slots", () => {
  /** The only slot is taken, and a second task is queued behind it. */
  async function queuedBehind(kind: Stop["kind"] | undefined, over: Parameters<typeof threeGoals>[1] = {}) {
    const t = await threeGoals(kind, over);
    await mutate((d) => { d.lead!.concurrency = 1; });
    const { taskId } = await draftTask(rig, t.id, 2);
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const second = () => rig.svc.state().tasks.find((x) => x.id === taskId)!.state;
    expect(second()).toBe("queued");
    const holds = () => holdsSlot(rig.svc.state(), t.task());
    return { ...t, second, holds };
  }
  const askAbout = async (t: { id: string; taskId: string }) => {
    const about = rig.svc.state().userMessages[0]!.id;
    return result(await rig.call(t.id, "ask_user", { taskId: t.taskId, aboutMessageIds: [about], questions: [{ text: "Go on?", options: [{ label: "Go on" }, { label: "Wait" }] }] })).needsYouId;
  };

  test("reaching a user stop starts the next queued task, and passing it takes the slot back", async () => {
    const t = await queuedBehind("user");
    await t.finish(t.findId);
    expect(t.holds()).toBe(false);
    expect(t.second()).toBe("working");
    const later = await say("yes, build it");
    result(await t.send({ pastStop: t.findId, userMessageId: later, quote: "build it" }));
    expect(t.holds()).toBe(true);
    expect(t.second()).toBe("working");
  });

  test("a check stop keeps its slot until the user is asked about it", async () => {
    const t = await queuedBehind("check");
    await t.finish(t.findId);
    expect(t.holds()).toBe(true);
    expect(t.second()).toBe("queued");
    const card = await askAbout(t);
    expect(t.holds()).toBe(false);
    expect(t.second()).toBe("working");
    const later = await say("never mind");
    result(await rig.call(t.id, "withdraw_question", { needsYouId: card, userMessageId: later }));
    expect(t.holds()).toBe(true);
  });

  test("answering the question takes the slot back", async () => {
    const t = await queuedBehind("check");
    await t.finish(t.findId);
    const card = await askAbout(t);
    await rig.svc.request({ kind: "answer_needs_you", needsYouId: card, choice: "answer", answers: [{ questionId: "q1", optionId: "a" }] } as never, LOCAL);
    expect(t.holds()).toBe(true);
  });

  test("a question while the agent still works keeps the slot", async () => {
    const t = await queuedBehind("check");
    await askAbout(t);
    expect(t.holds()).toBe(true);
    expect(t.second()).toBe("queued");
  });

  test("setting a user stop where the task already is starts the next task", async () => {
    const t = await queuedBehind(undefined, { find: DONE });
    result(await t.setStop(t.findId, "user"));
    expect(t.second()).toBe("working");
  });

  test("passing one stop into a user stop starts the next task", async () => {
    const t = await queuedBehind("check", { find: DONE, build: { ...DONE, stop: { kind: "user", setAt: 1 } } });
    result(await t.send({ pastStop: t.findId }));
    expect(t.second()).toBe("working");
  });

  test("a goal the user marks done without proof reaches the stop as well", async () => {
    const t = await queuedBehind("user");
    await t.report("I cannot run it here.");
    result(await rig.call(t.id, "mark_goal_done", { goalId: t.findId, summary: "Asked", askUser: true, blocker: "it cannot be run here" }));
    const card = rig.svc.state().needsYou.find((n) => n.goalId === t.findId && n.resolvedAt === undefined)!;
    ctxOf().idleTold.add(t.taskId);
    await rig.svc.request({ kind: "answer_needs_you", needsYouId: card.id, choice: "mark_done_anyway" } as never, LOCAL);
    expect(t.goalOf(t.findId).state).toBe("done");
    expect(ctxOf().idleTold.has(t.taskId)).toBe(false);
    expect(t.second()).toBe("working");
  });
});

describe("stops on work that has not started", () => {
  const item = (title: string, msg: string, stops: (Stop["kind"] | undefined)[]) => ({
    title, short: title, areas: [title],
    goals: stops.map((stop, n) => ({ title: `${title} ${n}`, quote: "fix the login bug", userMessageId: msg, proof: REPORT, expects: "the commit", ...(stop ? { stop } : {}) })),
  });
  const kinds = (taskId: string) => rig.svc.state().tasks.find((t) => t.id === taskId)!.goals.map((g) => g.stop?.kind);

  test("create_task keeps them, and a rewrite that loses the user's needs later words", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say("please fix the login bug");
    const body = (stops: (Stop["kind"] | undefined)[]) => {
      return { ...item("Login", msg, stops), userMessageIds: [msg] };
    };
    const first = result(await rig.call(id, "create_task", body(["user", undefined])));
    expect(kinds(first.taskId)).toEqual(["user", undefined]);
    const kept = result(await rig.call(id, "create_task", { ...body(["user", undefined]), replaceDraftId: first.taskId }));
    expect(String(kept.note ?? "")).not.toContain("had a stop");
    for (const weaker of [["check", undefined], [undefined, "user"], [undefined, undefined]] as const) {
      const r = await rig.call(id, "create_task", { ...body([...weaker]), replaceDraftId: kept.taskId });
      expect(code(r)).toBe("NOT_ASKED");
      expect(!r.ok && r.error.message).toContain('had a stop after "Login 0" (user)');
    }
    expect(kinds(kept.taskId)).toEqual(["user", undefined]);
    const later = await say("no need to ask me first");
    const lost = result(await rig.call(id, "create_task", { ...body(["check", undefined]), userMessageIds: [msg, later], replaceDraftId: kept.taskId }));
    expect(lost.note).toContain('had a stop after "Login 0" (user)');
    // A check is the Lead's own, so losing it is only said.
    const none = result(await rig.call(id, "create_task", { ...body([undefined, "check"]), replaceDraftId: lost.taskId }));
    expect(none.note).toContain('had a stop after "Login 0" (check)');
  });

  test("a to-do change that loses the user's stop on the words that asked for it waits for the user's OK", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say("please fix the login bug");
    const { taskId } = result(await rig.call(id, "create_task", { ...item("Login", msg, ["user", undefined]), userMessageIds: [msg] }));
    const goal = (title: string, stop?: Stop["kind"]) => ({ title, quote: "fix the login bug", proof: REPORT, expects: "the commit", ...(stop ? { stop } : {}) });
    const update = async (change: object, cited: string, quote: string) =>
      result(await rig.call(id, "update_todos", { userMessageId: cited, quote, changes: [{ why: "w", ...change }] }));
    const pending = () => rig.svc.state().tasks.find((t) => t.id === taskId)!.todos!.pending !== undefined;
    const into = (title: string, ...goals: object[]) => ({ title, short: title, goals });

    const split = await update({ op: "split", taskId, into: [into("Fix", goal("Fix", "user")), into("Ship", goal("Ship"))] }, msg, "fix the login bug");
    expect(split.note).toContain("do not keep every stop with work after it");
    expect(pending()).toBe(true);
    await rig.svc.request({ kind: "todo_keep", taskId } as never, LOCAL);

    const moved = { op: "change_scope", taskId, goals: [goal("Fix"), goal("Ship", "user")] };
    expect((await update(moved, msg, "fix the login bug")).note).toContain("do not keep every stop");
    expect(pending()).toBe(true);
    expect(kinds(taskId)).toEqual(["user", undefined]);
    await rig.svc.request({ kind: "todo_keep", taskId } as never, LOCAL);

    const later = await say("just fix the login bug, no need to ask me");
    await rig.svc.request({ kind: "rebind_message", userMessageId: later, taskId } as never, LOCAL);
    await update(moved, later, "fix the login bug");
    expect(pending()).toBe(false);
    expect(kinds(taskId)).toEqual([undefined, "user"]);
  });

  test("a plan keeps them through the OK, a change of scope, a split and a merge", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const msg = await say("please fix the login bug");
    const planItem = (title: string, stops: (Stop["kind"] | undefined)[]) => {
      const { areas: _areas, ...rest } = item(title, msg, stops);
      return { ...rest, orderNote: "", after: [] };
    };
    const planId = result(await rig.call(id, "propose_todos", {
      source: { kind: "chat", userMessageIds: [msg] }, intro: "The plan.", leftOut: [],
      items: [planItem("One", ["user", undefined]), planItem("Two", ["check", undefined]), planItem("Three", ["user", undefined]), planItem("Four", [undefined])],
    })).planId;
    const { plan } = (await rig.svc.request({ kind: "get_plan", planId } as never, LOCAL)) as { plan: { items: { goals: { stop?: object }[] }[] } };
    expect(plan.items[0]!.goals.map((g) => g.stop)).toEqual([{ kind: "user" }, undefined]);
    await rig.svc.request({ kind: "confirm_plan", planId } as never, LOCAL);
    const byTitle = (title: string) => rig.svc.state().tasks.find((t) => t.title === title && !t.todos?.dropped)!;
    expect(kinds(byTitle("One").id)).toEqual(["user", undefined]);
    expect(kinds(byTitle("Two").id)).toEqual(["check", undefined]);

    const goals = (...stops: (Stop["kind"] | undefined)[]) =>
      stops.map((stop, n) => ({ title: `New ${n}`, quote: "fix the login bug", proof: REPORT, expects: "the commit", ...(stop ? { stop } : {}) }));
    const update = async (change: object) => result(await rig.call(id, "update_todos", { changes: [{ why: "w", ...change }] }));
    const ok = (taskId: string) => rig.svc.request({ kind: "todo_ok", taskId } as never, LOCAL);

    const two = byTitle("Two").id;
    expect((await update({ op: "change_scope", taskId: two, goals: goals("user", undefined) })).note).toBeUndefined();
    const pending = buildLeadTaskDetail(rig.svc.state(), two) as { todos: { pending: { goals: { stop?: object }[] } } };
    expect(pending.todos.pending.goals.map((g) => g.stop)).toEqual([{ kind: "user" }, undefined]);
    await ok(two);
    expect(kinds(two)).toEqual(["user", undefined]);
    expect((await update({ op: "change_scope", taskId: two, goals: goals(undefined) })).note).toContain('had a stop after "New 0" (user)');
    await rig.svc.request({ kind: "todo_keep", taskId: two } as never, LOCAL);

    const three = byTitle("Three").id;
    const part = (title: string, stops: (Stop["kind"] | undefined)[]) => ({ title, short: title, goals: goals(...stops) });
    const split = await update({ op: "split", taskId: three, into: [part("Three A", [undefined]), part("Three B", ["user", undefined])] });
    expect(split.note).toBeUndefined();
    await ok(three);
    const all = () => rig.svc.state().tasks.filter((t) => t.state === "draft" && !t.todos?.dropped);
    expect(all().map((t) => t.goals.map((g) => g.stop?.kind))).toContainEqual(["user", undefined]);
    expect(kinds(byTitle("Three B").id)).toEqual(["user", undefined]);

    const merge = await update({ op: "merge", taskIds: [two, byTitle("Four").id], into: part("Both", ["user", undefined]) });
    expect(merge.note).toBeUndefined();
    await ok(two);
    expect(kinds(two)).toEqual(["user", undefined]);
  });

  test("the draft's digest changes with a stop, and only then", () => {
    const plain = makeTask({ goals: [makeGoal({ id: "g" })] });
    const stopped = makeTask({ goals: [makeGoal({ id: "g", stop: { kind: "user", setAt: 1 } })] });
    expect(draftDigest(stopped)).not.toBe(draftDigest(plain));
  });
});

test("a stored goal from before stops loads unchanged", () => {
  const old = makeGoal({ id: "11111111-1111-4111-8111-111111111111" });
  expect(LeadGoalSchema.parse(old)).toEqual(old as LeadGoal);
  expect(store({ tasks: [makeTask({ goals: [old] })] }).tasks[0]!.goals[0]).not.toHaveProperty("stop");
});

test("stops are read strictly", () => {
  const input = LEAD_TOOL_SPECS.find((s) => s.name === "change_task")!.input;
  const op = { taskId: "t", op: "set_stop", goalId: "g" };
  expect(input.safeParse({ ...op, stop: null }).success).toBe(true);
  for (const bad of [op, { ...op, stop: "maybe" }, { ...op, stop: "user", why: "x" }]) expect(input.safeParse(bad).success).toBe(false);
});
