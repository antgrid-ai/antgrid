import { afterEach, expect, test } from "bun:test";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { liveDecisionsFor, unusedDecisions } from "../../src/lead/decisions";
import { LOCAL, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const decisions = () => rig.svc.state().decisions;
const RULE = "Leave each fix on the agent's branch";

async function say(text: string): Promise<string> {
  const said = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  return String(said.messageId);
}

async function unusedRule(leadId: string): Promise<{ did: string; msg: string }> {
  const msg = await say(`${RULE}: no push, no pull request.`);
  const r = await rig.call(leadId, "record_decision", { taskId: null, text: "Leave each fix on its branch", quote: RULE, userMessageId: msg });
  return { did: String((r as unknown as { result: { decisionId: string } }).result.decisionId), msg };
}

const createWith = async (leadId: string, n: number, decisionIds: string[], alsoCites: string[] = []) => {
  const named = await say(`please fix bug number ${n}`);
  const made = await rig.call(leadId, "create_task", {
    title: `Fix bug ${n}`, short: `Bug ${n}`, areas: [`area-${n}`], userMessageIds: [named, ...alsoCites], decisionIds,
    goals: [{ title: "Fix it", quote: `fix bug number ${n}`, userMessageId: named, proof: { kind: "report" }, expects: "the commit" }],
  });
  return String((made as unknown as { result: { taskId: string } }).result.taskId);
};

test("a decision named for two created tasks is held by both, each with its own copy and the same source", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const { did, msg } = await unusedRule(id);
  const one = await createWith(id, 1, [did]);
  const two = await createWith(id, 2, [did]);
  const mine = (t: string) => liveDecisionsFor(rig.svc.state(), t);
  expect(mine(one)).toHaveLength(1);
  expect(mine(two)).toHaveLength(1);
  expect(mine(one)[0]!.id).not.toBe(mine(two)[0]!.id);
  expect(mine(two)[0]).toMatchObject({ text: "Leave each fix on its branch", quote: RULE, sourceMessageId: msg, scope: "task", scopeBy: "lead", at: mine(one)[0]!.at });
  expect(decisions().filter((d) => d.scope === "project")).toHaveLength(0);

  for (const [taskId, n] of [[one, 1], [two, 2]] as const) {
    await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const r = await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: `W${n}`, instruction: "Fix it." });
    const workerId = String((r as unknown as { result: { workerId: string } }).result.workerId);
    const prompt = rig.injected.find((l) => l.kind === "lead-instruction" && l.sessionId === workerId)!.text;
    expect(prompt).toContain(`- "${RULE}"`);
  }
});

test("naming the decision again for a task that already holds a copy adds no second copy", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const { did } = await unusedRule(id);
  await createWith(id, 1, [did]);
  const two = await createWith(id, 2, [did]);
  await createWith(id, 3, [did]);
  expect(decisions().filter((d) => d.state === "live")).toHaveLength(3);
  expect(liveDecisionsFor(rig.svc.state(), two)).toHaveLength(1);
});

test("a task that names the rule and cites its message takes the copy a discarded draft let go, and holds the rule once", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const { did, msg } = await unusedRule(id);
  await createWith(id, 1, [did], [msg]);
  const two = await createWith(id, 2, [did]);
  await rig.svc.request({ kind: "discard_draft", taskId: two } as never, LOCAL);
  expect(unusedDecisions(rig.svc.state())).toHaveLength(1);

  const three = await createWith(id, 3, [did], [msg]);
  expect(liveDecisionsFor(rig.svc.state(), three).map((d) => d.quote)).toEqual([RULE]);
  expect(unusedDecisions(rig.svc.state())).toHaveLength(0);
});

test("moving the rule's message takes the copies only from the tasks it leaves, and the task it joins holds the rule once", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const { did, msg } = await unusedRule(id);
  const one = await createWith(id, 1, [did], [msg]);
  const two = await createWith(id, 2, [did], [msg]);
  const three = await createWith(id, 3, [did]);
  const four = await createWith(id, 4, []);
  await rig.svc.request({ kind: "rebind_message", userMessageId: msg, taskId: four } as never, LOCAL);

  const mine = (t: string) => liveDecisionsFor(rig.svc.state(), t).map((d) => d.quote);
  expect(mine(four)).toEqual([RULE]);
  expect(mine(three)).toEqual([RULE]);
  expect(mine(one)).toEqual([]);
  expect(mine(two)).toEqual([]);
  expect(unusedDecisions(rig.svc.state())).toHaveLength(0);
});

test("a confirmed plan whose items list the same decision gives every task its own", async () => {
  rig = makeRig();
  writeFileSync(join(rig.repo, "TODO.md"), "- do thing 1\n- do thing 2\n- do thing 3\n");
  const id = await openLeadRow(rig);
  const { did } = await unusedRule(id);
  const item = (n: number, ids: string[]) => ({
    title: `Item ${n}`, short: `I${n}`, orderNote: "", after: [] as number[], decisionIds: ids,
    goals: [{ title: `Do ${n}`, quote: `do thing ${n}`, proof: { kind: "report" }, expects: "the report says it is done" }],
  });
  const p = await rig.call(id, "propose_todos", {
    source: { kind: "file", path: "TODO.md" }, intro: "Plan.", leftOut: [],
    items: [item(1, [did]), item(2, [did]), item(3, [did])],
  });
  const planId = String(((p as any).result as { planId: string }).planId);
  await rig.svc.request({ kind: "confirm_plan", planId } as never, LOCAL);
  const tasks = rig.svc.state().tasks;
  expect(tasks).toHaveLength(3);
  for (const t of tasks) {
    expect(liveDecisionsFor(rig.svc.state(), t.id).map((d) => d.quote)).toEqual([RULE]);
  }
  expect(new Set(decisions().map((d) => d.id)).size).toBe(3);
});

test("a proposed plan tells the Lead what the OK starts and what Keep going changes", async () => {
  rig = makeRig();
  writeFileSync(join(rig.repo, "TODO.md"), "- do thing 1\n- do thing 2\n");
  const id = await openLeadRow(rig);
  const item = (n: number) => ({
    title: `Item ${n}`, short: `I${n}`, orderNote: "", after: [] as number[],
    goals: [{ title: `Do ${n}`, quote: `do thing ${n}`, proof: { kind: "report" }, expects: "the report says it is done" }],
  });
  const p = await rig.call(id, "propose_todos", { source: { kind: "file", path: "TODO.md" }, intro: "Plan.", leftOut: [], items: [item(1), item(2)] });
  const result = (p as unknown as { result: { whatOkDoes: string; keepGoing: boolean } }).result;
  expect(result.keepGoing).toBe(false);
  expect(result.whatOkDoes).toContain("starts the first item now");
  expect(result.whatOkDoes).toContain("only while Keep going is on");
});

test("making one copy hold for every task ends the other tasks' copies, so each agent hears the rule once", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const { did } = await unusedRule(id);
  const one = await createWith(id, 1, [did]);
  const two = await createWith(id, 2, [did]);
  const copyOfTwo = liveDecisionsFor(rig.svc.state(), two).find((x) => x.scope === "task")!;
  await rig.svc.request({ kind: "set_decision_scope", decisionId: copyOfTwo.id, scope: "project" } as never, LOCAL);
  const live = decisions().filter((x) => x.state === "live" && x.quote === RULE);
  expect(live).toHaveLength(1);
  expect(live[0]!.scope).toBe("project");
  for (const t of [one, two]) expect(liveDecisionsFor(rig.svc.state(), t).filter((x) => x.quote === RULE)).toHaveLength(1);
});

test("replacing or dropping one task's copy names the copies other tasks still hold", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const { did } = await unusedRule(id);
  const one = await createWith(id, 1, [did]);
  const two = await createWith(id, 2, [did]);
  const three = await createWith(id, 3, [did]);
  const copyOn = (t: string) => liveDecisionsFor(rig.svc.state(), t)[0]!.id;
  const [c1, c2, c3] = [copyOn(one), copyOn(two), copyOn(three)];

  const later = await say("Push the fix for bug 1 after all.");
  const supersede = (taskId: string, supersedes: string) =>
    rig.call(id, "record_decision", { taskId, text: "Push the fix for bug 1", quote: "Push the fix for bug 1", userMessageId: later, supersedes });
  const crossed = await supersede(one, c2);
  expect(crossed).toMatchObject({ ok: false, error: { code: "INVALID_ARGUMENT" } });
  expect(JSON.stringify(crossed)).toContain(`belongs to \\"Fix bug 2\\"; give that task's id`);
  const replaced = await supersede(one, c1);
  expect(replaced.ok).toBe(true);
  const again = await say("Push the fix for bug 1 today.");
  const stale = await rig.call(id, "record_decision", {
    taskId: one, text: "Push the fix for bug 1 today", quote: "Push the fix for bug 1 today", userMessageId: again, supersedes: c1,
  });
  expect(JSON.stringify(stale)).toContain("no longer live");
  const others = (replaced as unknown as { result: { otherCopies: Array<{ decisionId: string; taskId: string; task: string }> } }).result.otherCopies;
  expect(others).toEqual([
    { decisionId: c2, taskId: two, task: "Fix bug 2" },
    { decisionId: c3, taskId: three, task: "Fix bug 3" },
  ]);

  const forget = await say("Forget the branch rule for bug 2.");
  const dropped = await rig.call(id, "drop_decision", { decisionId: c2, quote: "Forget the branch rule", userMessageId: forget });
  expect((dropped as unknown as { result: { otherCopies: unknown } }).result.otherCopies).toEqual([{ decisionId: c3, taskId: three, task: "Fix bug 3" }]);

  const last = await say("Forget the branch rule for bug 3 too.");
  const lastDrop = await rig.call(id, "drop_decision", { decisionId: c3, quote: "Forget the branch rule", userMessageId: last });
  expect((lastDrop as unknown as { result: Record<string, unknown> }).result).not.toHaveProperty("otherCopies");
});
