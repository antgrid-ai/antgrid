import { afterEach, describe, expect, test } from "bun:test";
import { mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { answerLeadQuestion } from "../../src/lead/commands/ask-user";
import { confirmPlan, keepGoingPicks, namesItem, onTaskFinishedForTodos, renderOkText } from "../../src/lead/commands/todos";
import { LeadStoreStateSchema, authorizes, citesTask, taskBaseBranch, type LeadStoreState, type LeadTask } from "../../src/lead/contracts";
import { draftDigest } from "../../src/lead/draft-digest";
import { LOCAL, draftTask, makeRig, openLeadRow, until, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const FILE = "TODO.md";
const FILE_TEXT = "- do thing 1\n- do thing 2\n- do thing 3\n- do thing 4\n- run bun test please\n";

const item = (n: number, over: Record<string, unknown> = {}) => ({
  title: `Item ${n}`,
  short: `I${n}`,
  orderNote: "",
  after: [] as number[],
  goals: [{ title: `Do ${n}`, quote: `do thing ${n}`, proof: { kind: "report" }, expects: "the report says it is done" }],
  ...over,
});

const filePlan = (items: unknown[], over: Record<string, unknown> = {}) => ({
  source: { kind: "file", path: FILE },
  intro: "Here is the plan.",
  items,
  leftOut: [],
  ...over,
});

function setup(over: Parameters<typeof makeRig>[0] = {}) {
  rig = makeRig(over);
  writeFileSync(join(rig.repo, FILE), FILE_TEXT);
  return openLeadRow(rig);
}

const state = () => rig.svc.state();
const task = (title: string): LeadTask => state().tasks.find((t) => t.title === title)!;
const wait = (ms = 8) => new Promise((r) => setTimeout(r, ms));

async function propose(id: string, items: unknown[], over: Record<string, unknown> = {}): Promise<string> {
  const r = await rig.call(id, "propose_todos", filePlan(items, over));
  if (!r.ok) throw new Error(`propose refused: ${JSON.stringify(r.error)}`);
  return String(((r as any).result as { planId: string }).planId);
}

async function confirm(planId: string, answers?: unknown) {
  return rig.svc.request({ kind: "confirm_plan", planId, ...(answers ? { answers } : {}) } as never, LOCAL);
}

async function chat(text: string): Promise<string> {
  const said = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  return String(said.messageId);
}

/** A confirmed plan of `n` plain items; the first one is started by the confirm. */
async function confirmed(id: string, n = 3, mk: (i: number) => Record<string, unknown> = () => ({})) {
  const planId = await propose(id, Array.from({ length: n }, (_, i) => item(i + 1, mk(i + 1))));
  await confirm(planId);
  return planId;
}

describe("propose and confirm", () => {
  test("a file plan creates no tasks and authorizes nothing until the user confirms", async () => {
    const id = await setup();
    const planId = await propose(id, [item(1), item(2)]);
    expect(state().tasks).toHaveLength(0);
    expect(state().todos.plans.find((p) => p.id === planId)).toMatchObject({ status: "waiting", source: { kind: "file", path: FILE } });
    expect(state().userMessages).toHaveLength(0);
  });

  test("a goal quote that is not in the file is refused", async () => {
    const id = await setup();
    const r = await rig.call(id, "propose_todos", filePlan([item(1, { goals: [{ title: "x", quote: "never written there", proof: { kind: "report" }, expects: "the report says it is done" }] })]));
    expect(r).toMatchObject({ ok: false, error: { code: "QUOTE_NOT_IN_FILE" } });
  });

  test("a path inside .git is refused", async () => {
    const id = await setup();
    const r = await rig.call(id, "propose_todos", filePlan([item(1)], { source: { kind: "file", path: ".git/config" } }));
    expect(r.ok).toBe(false);
  });

  test("an imported file cannot be proposed again, whatever the case on Windows", async () => {
    const id = await setup();
    await confirm(await propose(id, [item(1)]));
    expect(await rig.call(id, "propose_todos", filePlan([item(2)]))).toMatchObject({ ok: false, error: { code: "ALREADY_IMPORTED" } });
    if (process.platform === "win32") {
      const r = await rig.call(id, "propose_todos", filePlan([item(2)], { source: { kind: "file", path: FILE.toLowerCase() } }));
      expect(r).toMatchObject({ ok: false, error: { code: "ALREADY_IMPORTED" } });
    }
  });

  test("an item may only wait on an earlier item", async () => {
    const id = await setup();
    expect(await rig.call(id, "propose_todos", filePlan([item(1, { after: [2] }), item(2)]))).toMatchObject({ ok: false, error: { code: "BAD_DEPENDENCY" } });
    expect(await rig.call(id, "propose_todos", filePlan([item(1, { after: [1] })]))).toMatchObject({ ok: false, error: { code: "BAD_DEPENDENCY" } });
  });

  test("an item may carry several merge goals, each target checked on its own", async () => {
    const id = await setup();
    const merge = { title: "m", quote: "do thing 1", proof: { kind: "merge", into: "main" }, expects: "the merge commit" };
    const backport = { ...merge, title: "b", proof: { kind: "merge", into: "development" } };
    expect((await rig.call(id, "propose_todos", filePlan([item(1, { goals: [merge, backport] })]))).ok).toBe(true);
  });

  test("a second plan replaces the waiting one with or without naming it, and only a waiting plan can be named", async () => {
    const id = await setup();
    const first = await propose(id, [item(1)]);
    const unnamed = await rig.call(id, "propose_todos", filePlan([item(2)]));
    expect(unnamed.ok).toBe(true);
    const second = String((unnamed as any).result.planId);
    expect((unnamed as any).result.replacedPlanIds).toEqual([first]);
    expect(String((unnamed as any).result.replaced)).toContain("replaced");
    expect(state().todos.plans.find((p) => p.id === first)!.status).toBe("replaced");
    expect(state().todos.plans.filter((p) => p.status === "waiting").map((p) => p.id)).toEqual([second]);
    const named = await rig.call(id, "propose_todos", filePlan([item(3)], { replacesPlanId: second }));
    expect(named.ok).toBe(true);
    expect(state().todos.plans.find((p) => p.id === second)!.status).toBe("replaced");
    expect(await rig.call(id, "propose_todos", filePlan([item(4)], { replacesPlanId: second }))).toMatchObject({ ok: false, error: { code: "PLAN_NOT_WAITING" } });
    const fresh = await rig.call(id, "propose_todos", filePlan([item(1)]));
    expect((fresh as any).result.replacedPlanIds).toHaveLength(1);
  });

  test("a plan with nothing waiting reports no replacement", async () => {
    const id = await setup();
    const r = await rig.call(id, "propose_todos", filePlan([item(1)]));
    expect((r as any).result.replacedPlanIds).toBeUndefined();
  });

  test("a replacing plan that is not named still restates the old card's item index", async () => {
    const id = await setup();
    const said = await chat("which parser should we use?");
    const asked = await rig.call(id, "ask_user", { aboutMessageIds: [said], questions: [{ text: "Which?", options: [{ label: "A", recommended: true }, { label: "B" }] }] });
    const one = String(((asked as any).result as { needsYouId: string }).needsYouId);
    await propose(id, [item(1), item(2)], { questionIds: [one], questionItems: [{ questionId: one, itemIndex: 1 }] });
    expect(state().needsYou.find((n) => n.id === one)!.ask!.itemIndex).toBe(1);
    await propose(id, [item(1)]);
    expect(state().needsYou.find((n) => n.id === one)!.ask!.itemIndex).toBeUndefined();
  });

  test("confirming makes one draft per item, each with its own plan_ok, and starts the first", async () => {
    const id = await setup();
    const planId = await propose(id, [
      item(1),
      item(2, { after: [1] }),
    ]);
    await confirm(planId);
    const [a, b] = [task("Item 1"), task("Item 2")];
    expect(a.todos?.confirmed).toMatchObject({ by: "plan", planId });
    expect(["queued", "working"]).toContain(a.state);
    expect(b.state).toBe("draft");
    expect(b.afterTaskIds).toEqual([a.id]);
    const ok = state().userMessages.filter((m) => m.via === "plan_ok");
    expect(ok).toHaveLength(2);
    for (const t of [a, b]) {
      const mine = ok.filter((m) => m.taskId === t.id);
      expect(mine).toHaveLength(1);
      expect(t.goals.every((g) => g.sourceMessageId === mine[0]!.id)).toBe(true);
      expect(authorizes(mine[0]!)).toBe(false);
    }
    expect(state().todos.plans.find((p) => p.id === planId)).toMatchObject({ status: "confirmed", taskIds: [a.id, b.id] });
    expect(state().todos.imports.map((x) => x.path)).toEqual([FILE]);
  });

  test("a goal that needs a file keeps that mark when the plan is confirmed", async () => {
    const id = await setup();
    const goal = { title: "Do 1", quote: "do thing 1", needsEvidence: true, proof: { kind: "report" }, expects: "the report names the log file" };
    await confirm(await propose(id, [item(1, { goals: [goal] }), item(2)]));
    expect(task("Item 1").goals[0]!.needsEvidence).toBe(true);
    expect(task("Item 2").goals[0]!.needsEvidence).toBeUndefined();
  });

  test("a file import is recorded by path, and a plan without links records no url", async () => {
    const id = await setup();
    await confirm(await propose(id, [item(1)]));
    expect(state().todos.imports).toHaveLength(1);
    expect(state().todos.imports[0]).toMatchObject({ path: FILE });
    expect(state().todos.imports[0]!.url).toBeUndefined();
  });

  test("a confirm made by the Lead is refused", async () => {
    await expect(confirmPlan({} as never, "lead", { planId: "x" })).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
  });

  test("a plan is confirmed once", async () => {
    const id = await setup();
    const planId = await propose(id, [item(1)]);
    await confirm(planId);
    await expect(confirm(planId)).rejects.toMatchObject({ code: "PLAN_NOT_WAITING" });
  });

  test("confirming with a whole-plan question open confirms, shows the question, starts nothing and leaves the card open", async () => {
    const id = await setup();
    const said = await chat("which parser should we use?");
    await rig.call(id, "ask_user", { aboutMessageIds: [said], questions: [{ text: "Item 1 or Item 2 first?", options: [{ label: "Item 1", recommended: true }, { label: "Item 2" }] }] });
    const row = state().needsYou.find((n) => n.kind === "lead_question")!;
    const planId = await propose(id, [item(1), item(2)], { questionIds: [row.id] });
    const out = (await confirm(planId)) as any;
    expect(state().todos.plans.find((p) => p.id === planId)!.status).toBe("confirmed");
    expect(out.started).toBeUndefined();
    expect(String(out.notStarted)).toContain("not started");
    expect(out.openQuestions).toEqual([{ needsYouId: row.id, questions: ["Item 1 or Item 2 first?"] }]);
    expect(state().needsYou.find((n) => n.id === row.id)!.resolvedAt).toBeUndefined();
    expect(state().tasks.filter((t) => t.state !== "draft")).toHaveLength(0);
  });

  test("with keep going on, an open question still holds the item it is about, and the bridge starts nothing the question covers", async () => {
    const id = await setup();
    await rig.svc.request({ kind: "set_keep_going", on: true } as never, LOCAL);
    const said = await chat("which parser should we use?");
    await rig.call(id, "ask_user", { aboutMessageIds: [said], questions: [{ text: "Item 1 or Item 2 first?", options: [{ label: "Item 1", recommended: true }, { label: "Item 2" }] }] });
    const row = state().needsYou.find((n) => n.kind === "lead_question")!;
    const planId = await propose(id, [item(1), item(2)], { questionIds: [row.id] });
    await confirm(planId);
    await wait(80);
    expect(state().tasks.filter((t) => t.state !== "draft")).toHaveLength(0);
  });

  test("a question about a later item does not hold item 1, which starts", async () => {
    const id = await setup();
    const said = await chat("which parser should we use?");
    await rig.call(id, "ask_user", { aboutMessageIds: [said], questions: [{ text: "Which parser for item 2?", options: [{ label: "A", recommended: true }, { label: "B" }] }] });
    const row = state().needsYou.find((n) => n.kind === "lead_question")!;
    const planId = await propose(id, [item(1), item(2)], { questionIds: [row.id], questionItems: [{ questionId: row.id, itemIndex: 1 }] });
    const out = (await confirm(planId)) as any;
    expect(out.started).toBeDefined();
    expect(out.notStarted).toBeUndefined();
    expect(out.openQuestions).toEqual([{ needsYouId: row.id, questions: ["Which parser for item 2?"], aboutItem: 1 }]);
    expect(state().needsYou.find((n) => n.id === row.id)!.resolvedAt).toBeUndefined();
  });

  test("a question about item 1 holds item 1; a card with only some of its questions answered stays open untouched", async () => {
    const id = await setup();
    const said = await chat("which parser should we use?");
    await rig.call(id, "ask_user", {
      aboutMessageIds: [said],
      questions: [
        { text: "First?", options: [{ label: "A", recommended: true }, { label: "B" }] },
        { text: "Second?", options: [{ label: "C", recommended: true }, { label: "D" }] },
      ],
    });
    const row = state().needsYou.find((n) => n.kind === "lead_question")!;
    const planId = await propose(id, [item(1), item(2)], { questionIds: [row.id], questionItems: [{ questionId: row.id, itemIndex: 0 }] });
    const q = row.ask!.questions[0]!;
    const out = (await confirm(planId, [{ questionId: q.id, optionId: q.options[0]!.id }])) as any;
    expect(out.started).toBeUndefined();
    expect(out.openQuestions).toHaveLength(1);
    expect(out.partialAnswersNotRecorded).toEqual([row.id]);
    expect(state().needsYou.find((n) => n.id === row.id)!.resolvedAt).toBeUndefined();
    expect(state().needsYou.find((n) => n.id === row.id)!.ask!.answerMessageIds ?? []).toHaveLength(0);
  });

  test("the plan's questions answered at the confirm are recorded, and nothing is reported open", async () => {
    const id = await setup();
    const said = await chat("which parser should we use?");
    const asked = await rig.call(id, "ask_user", {
      aboutMessageIds: [said],
      questions: [{ text: "Item 1 or Item 2 first?", options: [{ label: "Item 1", recommended: true }, { label: "Item 2" }] }],
    });
    expect(asked.ok).toBe(true);
    const row = state().needsYou.find((n) => n.kind === "lead_question")!;
    const planId = await propose(id, [item(1), item(2)], { questionIds: [row.id] });
    const q = row.ask!.questions[0]!;
    await confirm(planId, [{ questionId: q.id, optionId: q.options[0]!.id }]);
    expect(state().todos.plans.find((p) => p.id === planId)!.status).toBe("confirmed");
    expect(state().needsYou.find((n) => n.id === row.id)!.resolvedAt).toBeDefined();
  });

  test("answers on two question cards each go to their own card", async () => {
    const id = await setup();
    const ask = async (said: string, text: string, labels: [string, string]) => {
      const r = await rig.call(id, "ask_user", { aboutMessageIds: [said], questions: [{ text, options: [{ label: labels[0], recommended: true }, { label: labels[1] }] }] });
      return String(((r as any).result as { needsYouId: string }).needsYouId);
    };
    const one = await ask(await chat("which parser should we use?"), "Which parser?", ["Fast parser", "Strict parser"]);
    const two = await ask(await chat("and should it ship together?"), "Ship it all at once?", ["All at once", "One by one"]);
    const row = (rowId: string) => state().needsYou.find((n) => n.id === rowId)!;
    const q1 = row(one).ask!.questions[0]!;
    const q2 = row(two).ask!.questions[0]!;
    expect(q1.id).toBe(q2.id);
    const planId = await propose(id, [item(1), item(2)], { questionIds: [one, two] });
    await confirm(planId, [
      { questionId: q1.id, needsYouId: one, optionId: q1.options[1]!.id },
      { questionId: q2.id, needsYouId: two, optionId: q2.options[0]!.id },
    ]);
    const said = (rowId: string) => row(rowId).ask!.answerMessageIds!.map((mid) => state().userMessages.find((m) => m.id === mid)!.text).join(" ");
    expect(said(one)).toContain("Strict parser");
    expect(said(one)).not.toContain("All at once");
    expect(said(two)).toContain("All at once");
  });

  test("a plan question may name the item it is about, within the plan's items, and a replacing plan restates it", async () => {
    const id = await setup();
    const ask = async (said: string, text: string) => {
      const r = await rig.call(id, "ask_user", { aboutMessageIds: [said], questions: [{ text, options: [{ label: "A", recommended: true }, { label: "B" }] }] });
      return String(((r as any).result as { needsYouId: string }).needsYouId);
    };
    const one = await ask(await chat("which parser should we use?"), "Which parser for item 2?");
    const two = await ask(await chat("and should it ship together?"), "Ship it all at once?");
    const row = (rowId: string) => state().needsYou.find((n) => n.id === rowId)!;
    const tryPlan = (over: Record<string, unknown>) => rig.call(id, "propose_todos", filePlan([item(1), item(2)], { questionIds: [one, two], ...over }));
    expect(await tryPlan({ questionItems: [{ questionId: one, itemIndex: 2 }] })).toMatchObject({ ok: false, error: { code: "INVALID_ARGUMENT" } });
    expect(await tryPlan({ questionItems: [{ questionId: crypto.randomUUID(), itemIndex: 0 }] })).toMatchObject({ ok: false, error: { code: "INVALID_ARGUMENT" } });
    expect(await tryPlan({ questionItems: [{ questionId: one, itemIndex: 0 }, { questionId: one, itemIndex: 1 }] })).toMatchObject({ ok: false, error: { code: "INVALID_ARGUMENT" } });
    expect(row(one).ask!.itemIndex).toBeUndefined();

    const planId = await propose(id, [item(1), item(2)], { questionIds: [one, two], questionItems: [{ questionId: one, itemIndex: 1 }] });
    expect(row(one).ask!.itemIndex).toBe(1);
    expect(row(two).ask!.itemIndex).toBeUndefined();
    expect(rig.svc.wire().needsYou.find((n) => n.id === one)!.ask!.itemIndex).toBe(1);

    const second = await propose(id, [item(1)], { replacesPlanId: planId, questionIds: [one, two] });
    expect(row(one).ask!.itemIndex).toBeUndefined();

    const third = await propose(id, [item(1), item(2)], { replacesPlanId: second, questionIds: [one], questionItems: [{ questionId: one, itemIndex: 1 }] });
    expect(row(one).ask!.itemIndex).toBe(1);
    await propose(id, [item(1)], { replacesPlanId: third });
    expect(row(one).ask!.itemIndex).toBeUndefined();
  });

  describe("an open question the Lead left off the plan", () => {
    const ask = async (id: string, said: string, over: Record<string, unknown> = {}) => {
      const r = await rig.call(id, "ask_user", { aboutMessageIds: [said], questions: [{ text: "Which?", options: [{ label: "A", recommended: true }, { label: "B" }] }], ...over });
      expect(r.ok).toBe(true);
      return String(((r as any).result as { needsYouId: string }).needsYouId);
    };
    const chatPlan = async (id: string, said: string, over: Record<string, unknown> = {}) => {
      const goals = [{ title: "x", quote: "do thing", userMessageId: said, proof: { kind: "report" }, expects: "the report says it is done" }];
      const r = await rig.call(id, "propose_todos", { source: { kind: "chat", userMessageIds: [said] }, intro: "x", items: [item(1, { goals }), item(2, { goals })], leftOut: [], ...over });
      expect(r.ok).toBe(true);
      return (r as any).result as { planId: string; addedQuestionIds?: string[] };
    };
    const plan = (planId: string) => state().todos.plans.find((p) => p.id === planId)!;

    test("is added when it is about the same message, and the OK starts nothing until it is answered", async () => {
      const id = await setup();
      const said = await chat("do thing please");
      const one = await ask(id, said);
      const out = await chatPlan(id, said);
      expect(out.addedQuestionIds).toEqual([one]);
      expect(plan(out.planId).questionIds).toEqual([one]);
      expect(rig.svc.wire().todos.plans.find((p) => p.id === out.planId)!.questionIds).toEqual([one]);
      const done = (await confirm(out.planId)) as any;
      expect(done.started).toBeUndefined();
      expect(state().tasks.filter((t) => t.state !== "draft")).toHaveLength(0);
    });

    test("is left alone when it is about another message or a task's own", async () => {
      const id = await setup();
      const other = await chat("what about the docs?");
      const said = await chat("do thing please");
      await ask(id, other);
      const first = await chatPlan(id, said);
      expect(first.addedQuestionIds).toBeUndefined();
      expect(plan(first.planId).questionIds).toEqual([]);
      const out = (await confirm(first.planId)) as any;
      expect(out.started).toBeDefined();
      await ask(id, said, { taskId: out.taskIds[0] });
      expect((await chatPlan(id, said)).addedQuestionIds).toBeUndefined();
    });

    test("is added to a file plan that names no message, and is not listed twice", async () => {
      const id = await setup();
      const one = await ask(id, await chat("which parser should we use?"));
      const first = await propose(id, [item(1)]);
      expect(plan(first).questionIds).toEqual([one]);
      const second = await propose(id, [item(1)], { questionIds: [one] });
      expect(plan(second).questionIds).toEqual([one]);
    });

    test("stays with the confirmed plan it was already on", async () => {
      const id = await setup();
      const said = await chat("do thing please");
      const one = await ask(id, said);
      const first = await chatPlan(id, said, { questionIds: [one], questionItems: [{ questionId: one, itemIndex: 1 }] });
      await confirm(first.planId);
      expect((await chatPlan(id, said)).addedQuestionIds).toBeUndefined();
      expect(state().needsYou.find((n) => n.id === one)!.ask!.itemIndex).toBe(1);
    });

    test("fits beside three the plan lists itself", async () => {
      const id = await setup();
      const said = await chat("do thing please");
      const first = await chatPlan(id, said);
      const taskId = ((await confirm(first.planId)) as any).taskIds[0];
      const own = [await ask(id, said, { taskId }), await ask(id, said, { taskId }), await ask(id, said, { taskId })];
      const open = [await ask(id, said), await ask(id, said), await ask(id, said)];
      const out = await chatPlan(id, said, { questionIds: own });
      expect(plan(out.planId).questionIds).toEqual([...own, ...open]);
      expect(LeadStoreStateSchema.safeParse(state()).success).toBe(true);
    });

    test("can be answered with the plan's other cards in one OK, however many questions they hold", async () => {
      const id = await setup();
      const said = await chat("do thing please");
      const questions = ["One?", "Two?", "Three?"].map((text) => ({ text, options: [{ label: "A", recommended: true }, { label: "B" }] }));
      const cards = [await ask(id, said, { questions }), await ask(id, said, { questions }), await ask(id, said, { questions })];
      const out = await chatPlan(id, said);
      expect(out.addedQuestionIds).toEqual(cards);
      const done = (await confirm(out.planId, cards.flatMap((needsYouId) => ["q1", "q2", "q3"].map((questionId) => ({ questionId, needsYouId, optionId: "a" }))))) as any;
      expect(done.started).toBeDefined();
      expect(state().needsYou.filter((n) => cards.includes(n.id) && n.resolvedAt === undefined)).toEqual([]);
    });
  });

  test("the to-do list limit is checked before the stored-task limit", async () => {
    const id = await setup();
    const said = await chat("do thing please");
    const big = (n: number) =>
      Array.from({ length: 30 }, (_, i) =>
        item(i + 1, { title: `Plan ${n} item ${i + 1}`, short: `P${n}-${i + 1}`, goals: [{ title: "x", quote: "do thing", userMessageId: said, proof: { kind: "report" }, expects: "the report says it is done" }] }),
      );
    for (let n = 1; n <= 3; n++) {
      const r = await rig.call(id, "propose_todos", { source: { kind: "chat", userMessageIds: [said] }, intro: "x", items: big(n), leftOut: [] });
      expect(r.ok).toBe(true);
      await confirm(String(((r as any).result as { planId: string }).planId));
    }
    const over = await rig.call(id, "propose_todos", { source: { kind: "chat", userMessageIds: [said] }, intro: "x", items: big(4), leftOut: [] });
    expect(over).toMatchObject({ ok: false, error: { code: "TODOS_FULL" } });
  }, 60_000);

  test("a chat plan quotes the owner's own message and binds it to the item", async () => {
    const id = await setup();
    const said = await chat("please do thing 1 and then do thing 2");
    const goals = (q: string) => [{ title: "x", quote: q, userMessageId: said, proof: { kind: "report" }, expects: "the report says it is done" }];
    const bad = await rig.call(id, "propose_todos", { source: { kind: "chat", userMessageIds: [said] }, intro: "x", items: [item(1, { goals: goals("never said") })], leftOut: [] });
    expect(bad).toMatchObject({ ok: false, error: { code: "QUOTE_NOT_FOUND" } });
    const ok = await rig.call(id, "propose_todos", { source: { kind: "chat", userMessageIds: [said] }, intro: "x", items: [item(1, { goals: goals("do thing 1") })], leftOut: [] });
    expect(ok.ok).toBe(true);
    await confirm(String(((ok as any).result as { planId: string }).planId));
    expect(state().userMessages.find((m) => m.id === said)!.taskId).toBe(task("Item 1").id);
  });
});

describe("the Lead's changes", () => {
  test("a move of a hand-placed item needs the owner's words", async () => {
    const id = await setup();
    await confirmed(id, 4);
    const three = task("Item 3");
    await rig.svc.request({ kind: "todo_move", taskId: three.id, toPosition: 1 } as never, LOCAL);
    expect(task("Item 3").todos!.handPlaced).toBe(true);
    const move = (extra: Record<string, unknown> = {}) =>
      rig.call(id, "update_todos", { changes: [{ op: "move", taskId: three.id, toPosition: 2, why: "reads better" }], ...extra });
    expect(await move()).toMatchObject({ ok: false, error: { code: "HAND_PLACED" } });
    await wait();
    const said = await chat("please move item 3 down one");
    const done = await move({ userMessageId: said, quote: "move item 3 down" });
    expect(done.ok).toBe(true);
    const last = task("Item 3").todos!.changes.at(-1)!;
    expect(last).toMatchObject({ kind: "moved", actor: "user_chat", userMessageId: said });
  });

  test("a citation must be the owner's chat text, containing the quote, and newer than their OK", async () => {
    const id = await setup();
    await confirmed(id, 3);
    const t = task("Item 2");
    const reword = (extra: Record<string, unknown>) =>
      rig.call(id, "update_todos", { changes: [{ op: "move", taskId: t.id, toPosition: 1, why: "w" }], ...extra });
    const hint = state().userMessages.find((m) => m.via === "plan_ok")!;
    expect(await reword({ userMessageId: hint.id, quote: "Item 2" })).toMatchObject({ ok: false, error: { code: "MESSAGE_NOT_ASKING" } });
    await wait();
    const said = await chat("move item 2 first");
    expect(await reword({ userMessageId: said, quote: "something else" })).toMatchObject({ ok: false, error: { code: "QUOTE_NOT_FOUND" } });
    expect((await reword({ userMessageId: said, quote: "move item 2" })).ok).toBe(true);
  });

  test("a scope change, split or drop with no citation waits for the owner and changes nothing", async () => {
    const id = await setup();
    await confirmed(id, 3);
    const t = task("Item 2");
    const goalsBefore = JSON.stringify(t.goals);
    const body = { title: "Part", short: "Part", goals: [{ title: "g", quote: "do thing 2", proof: { kind: "report" }, expects: "the report says it is done" }] };
    const r = await rig.call(id, "update_todos", {
      changes: [
        { op: "change_scope", taskId: t.id, goals: [{ title: "Rewrite", quote: "do thing 2", proof: { kind: "report" }, expects: "the report says it is done" }], why: "needs it" },
        { op: "split", taskId: task("Item 3").id, into: [body, { ...body, title: "Part two", short: "Part two" }], why: "too big" },
        { op: "drop", taskId: task("Item 3").id, why: "not needed" },
      ],
    });
    expect(r.ok).toBe(true);
    expect(((r as any).result as { proposed: string[] }).proposed).toContain(t.id);
    const after = task("Item 2");
    expect(JSON.stringify(after.goals)).toBe(goalsBefore);
    expect(after.todos!.needsOk).toBeDefined();
    expect(after.todos!.pending!.goals).toHaveLength(1);
    expect(task("Item 3").todos!.needsOk).toBeDefined();
    expect(task("Item 3").state).toBe("draft");
    expect(after.todos!.changes.at(-1)).toMatchObject({ kind: "scope_proposed", actor: "lead" });

    const said = await chat("start item 2 now");
    const start = await rig.call(id, "start_items", { taskIds: [t.id], userMessageId: said, quote: "start item 2" });
    expect(start).toMatchObject({ ok: false, error: { code: "NEEDS_OK" } });
    await expect(rig.svc.request({ kind: "start_task", taskId: t.id } as never, LOCAL)).rejects.toMatchObject({ code: "NEEDS_OK" });
    await rig.svc.request({ kind: "set_keep_going", on: true } as never, LOCAL);
    expect(task("Item 2").state).toBe("draft");
  });

  test("the owner's OK applies a proposal with a new plan_ok, and Keep drops it", async () => {
    const id = await setup();
    await confirmed(id, 3);
    const t = task("Item 2");
    await rig.call(id, "update_todos", { changes: [{ op: "change_scope", taskId: t.id, goals: [{ title: "Rewrite", quote: "do thing 2", proof: { kind: "report" }, expects: "the report says it is done" }], why: "w" }] });
    await rig.svc.request({ kind: "todo_ok", taskId: t.id } as never, LOCAL);
    const ok = task("Item 2");
    expect(ok.todos!.needsOk).toBeUndefined();
    expect(ok.todos!.pending).toBeUndefined();
    expect(ok.goals.map((g) => g.title)).toEqual(["Rewrite"]);
    const okMsg = state().userMessages.filter((m) => m.via === "plan_ok" && m.taskId === t.id).at(-1)!;
    expect(okMsg.text).toContain("- Rewrite");
    expect(ok.goals.every((g) => g.sourceMessageId === okMsg.id)).toBe(true);
    expect(ok.todos!.confirmed).toMatchObject({ by: "panel", okMessageId: okMsg.id });

    const u = task("Item 3");
    await rig.call(id, "update_todos", { changes: [{ op: "change_scope", taskId: u.id, goals: [{ title: "Rewrite", quote: "do thing 3", proof: { kind: "report" }, expects: "the report says it is done" }], why: "w" }] });
    await rig.svc.request({ kind: "todo_keep", taskId: u.id } as never, LOCAL);
    const kept = task("Item 3");
    expect(kept.todos!.pending).toBeUndefined();
    expect(kept.todos!.needsOk).toBeUndefined();
    expect(kept.goals.map((g) => g.title)).not.toContain("Rewrite");
  });

  test("a reword never needs the owner's OK and never touches goals", async () => {
    const id = await setup();
    await confirmed(id, 2);
    const t = task("Item 2");
    const goals = JSON.stringify(t.goals);
    const r = await rig.call(id, "update_todos", { changes: [{ op: "reword", taskId: t.id, title: "Second thing", short: "Second", why: "clearer" }] });
    expect(r.ok).toBe(true);
    const after = state().tasks.find((x) => x.id === t.id)!;
    expect(after.title).toBe("Second thing");
    expect(after.todos!.needsOk).toBeUndefined();
    expect(JSON.stringify(after.goals)).toBe(goals);
  });

  test("dependencies refuse a cycle, itself and an unknown task", async () => {
    const id = await setup();
    await confirmed(id, 3);
    const [a, b, c] = [task("Item 1"), task("Item 2"), task("Item 3")];
    const dep = (op: string, taskId: string, afterTaskId: string) =>
      rig.call(id, "update_todos", { changes: [{ op, taskId, afterTaskId, why: "order" }] });
    expect((await dep("add_dep", c.id, b.id)).ok).toBe(true);
    expect((await dep("add_dep", b.id, c.id)).ok).toBe(false);
    expect(await dep("add_dep", b.id, c.id)).toMatchObject({ error: { code: "BAD_DEPENDENCY" } });
    expect(await dep("add_dep", b.id, b.id)).toMatchObject({ error: { code: "BAD_DEPENDENCY" } });
    expect(await dep("add_dep", b.id, "no-such-task")).toMatchObject({ error: { code: "BAD_DEPENDENCY" } });
    expect((await dep("remove_dep", c.id, b.id)).ok).toBe(true);
    expect(a.id).toBeDefined();
  });

  test("a failing op leaves every earlier op in the same call unapplied", async () => {
    const id = await setup();
    await confirmed(id, 3);
    const t = task("Item 3");
    const r = await rig.call(id, "update_todos", {
      changes: [
        { op: "reword", taskId: t.id, title: "Renamed", why: "w" },
        { op: "add_dep", taskId: t.id, afterTaskId: t.id, why: "w" },
      ],
    });
    expect(r.ok).toBe(false);
    expect(task("Item 3").title).toBe("Item 3");
  });

  test("suggestions are limited to three, and a dismissed one is not suggested again", async () => {
    const id = await setup();
    await confirmed(id, 2);
    const s = (n: number) => ({ op: "suggest", title: `Idea ${n}`, short: `Idea ${n}`, why: "found it", goals: [{ title: "Do it", text: "do it" }] });
    expect((await rig.call(id, "update_todos", { changes: [s(1), s(2), s(3)] })).ok).toBe(true);
    expect(await rig.call(id, "update_todos", { changes: [s(4)] })).toMatchObject({ ok: false, error: { code: "SUGGESTIONS_FULL" } });
    const one = task("Idea 1");
    expect(one.todos).toMatchObject({ source: "lead" });
    expect(one.todos!.suggested).toBeDefined();
    await rig.svc.request({ kind: "suggestion_dismiss", taskId: one.id } as never, LOCAL);
    expect(state().tasks.find((t) => t.id === one.id)).toMatchObject({ state: "cancelled" });
    expect(state().tasks.find((t) => t.id === one.id)!.todos!.dropped).toMatchObject({ by: "user" });
    expect(await rig.call(id, "update_todos", { changes: [s(1)] })).toMatchObject({ ok: false, error: { code: "INVALID_ARGUMENT" } });
  });

  test("a suggestion found in a task is tagged as the agent's, and the owner adding it confirms the shown goals only", async () => {
    const id = await setup();
    await confirmed(id, 2);
    const found = task("Item 1").id;
    await rig.call(id, "update_todos", { changes: [{ op: "suggest", title: "Flaky test", short: "Flaky", why: "saw it", goals: [{ title: "Fix flake", text: "fix the flaky test" }], foundInTaskId: found }] });
    const sug = task("Flaky test");
    expect(sug.todos).toMatchObject({ source: "agent", foundInTaskId: found });
    await rig.svc.request({ kind: "suggestion_add", taskId: sug.id } as never, LOCAL);
    const added = task("Flaky test");
    expect(added.todos!.confirmed).toMatchObject({ by: "suggestion" });
    const ok = state().userMessages.find((m) => m.id === added.todos!.confirmed!.okMessageId)!;
    expect(ok).toMatchObject({ via: "plan_ok", taskId: added.id });
  });

  test("adding an item needs the owner's words and lands unconfirmed", async () => {
    const id = await setup();
    await confirmed(id, 2);
    const add = (extra: Record<string, unknown> = {}) =>
      rig.call(id, "update_todos", {
        changes: [{ op: "add", title: "Extra", short: "Extra", goals: [{ title: "Do extra", quote: "add the extra work", proof: { kind: "report" }, expects: "the report says it is done" }], why: "asked" }],
        ...extra,
      });
    expect(await add()).toMatchObject({ ok: false, error: { code: "NOT_ASKED" } });
    const said = await chat("please add the extra work");
    expect((await add({ userMessageId: said, quote: "add the extra work" })).ok).toBe(true);
    const extra = task("Extra");
    expect(extra.todos!.confirmed).toBeUndefined();
    expect(extra.todos!.changes.at(-1)).toMatchObject({ kind: "added", actor: "user_chat", userMessageId: said });
    await rig.svc.request({ kind: "todo_ok", taskId: extra.id } as never, LOCAL);
    expect(task("Extra").todos!.confirmed).toMatchObject({ by: "panel" });
  });

  test("Start on an unconfirmed item is the owner's OK of its card included", async () => {
    const id = await setup();
    await confirmed(id, 1);
    const said = await chat("please add the extra work");
    const r = await rig.call(id, "update_todos", {
      changes: [{ op: "add", title: "Extra", short: "Extra", goals: [{ title: "Do extra", quote: "add the extra work", proof: { kind: "report" }, expects: "the report says it is done" }], why: "asked" }],
      userMessageId: said,
      quote: "add the extra work",
    });
    expect(r.ok).toBe(true);
    const before = task("Extra");
    expect(before.todos!.confirmed).toBeUndefined();
    await rig.svc.request({ kind: "start_task", taskId: before.id } as never, LOCAL);
    const after = task("Extra");
    expect(after.todos!.confirmed).toMatchObject({ by: "card" });
    const okId = after.todos!.confirmed!.okMessageId;
    expect(state().userMessages.find((m) => m.id === okId)).toMatchObject({ via: "plan_ok", text: renderOkText(before) });
    expect(after.goals.map((g) => g.sourceMessageId)).toEqual([okId]);
  });

  test("a started task cannot be changed through the to-do list", async () => {
    const id = await setup();
    await confirmed(id, 2);
    const first = task("Item 1");
    const r = await rig.call(id, "update_todos", { changes: [{ op: "reword", taskId: first.id, title: "x", why: "w" }] });
    expect(r).toMatchObject({ ok: false, error: { code: "TASK_NOT_DRAFT" } });
  });

  test("a confirmed item cannot be rewritten through the draft tools", async () => {
    const id = await setup();
    await confirmed(id, 2);
    const t = task("Item 2");
    const said = await chat("do thing 2 differently");
    const replaced = await rig.call(id, "create_task", {
      title: "Item 2", short: "I2", areas: ["x"], userMessageIds: [said], replaceDraftId: t.id,
      goals: [{ title: "Other", quote: "do thing 2", userMessageId: said, proof: { kind: "report" }, expects: "the report says it is done" }],
    });
    expect(replaced).toMatchObject({ ok: false, error: { code: "ITEM_CONFIRMED" } });
    const dropped = await rig.call(id, "change_task", { taskId: t.id, op: "drop_goal", goalId: t.goals[0]!.id });
    expect(dropped).toMatchObject({ ok: false, error: { code: "ITEM_CONFIRMED" } });
  });

  test("fromFile re-reads the file and lands the change for the owner's OK", async () => {
    const id = await setup();
    await confirmed(id, 2);
    writeFileSync(join(rig.repo, FILE), `${FILE_TEXT}- a brand new line\n`);
    await wait();
    const said = await chat("read the todo again");
    const cite = { userMessageId: said, quote: "read the todo again" };
    const bad = await rig.call(id, "update_todos", {
      ...cite,
      changes: [{ op: "add", title: "New", short: "New", fromFile: FILE, goals: [{ title: "g", quote: "not in the file", proof: { kind: "report" }, expects: "the report says it is done" }], why: "w" }],
    });
    expect(bad).toMatchObject({ ok: false, error: { code: "QUOTE_NOT_IN_FILE" } });
    const good = await rig.call(id, "update_todos", {
      ...cite,
      changes: [
        { op: "add", title: "New", short: "New", fromFile: FILE, goals: [{ title: "g", quote: "a brand new line", proof: { kind: "report" }, expects: "the report says it is done" }], why: "w" },
        { op: "change_scope", taskId: task("Item 2").id, fromFile: FILE, goals: [{ title: "Two", quote: "do thing 2", proof: { kind: "report" }, expects: "the report says it is done" }], why: "re-read" },
      ],
    });
    expect(good.ok).toBe(true);
    expect(task("New").todos).toMatchObject({ fromFile: FILE });
    expect(task("New").todos!.confirmed).toBeUndefined();
    expect(task("Item 2").todos!.needsOk).toBeDefined();
    expect(state().todos.changeSets.at(-1)!.changeIds.length).toBe(2);
  });

  test("the finish card names the next item and keep going decides whether it starts", async () => {
    const id = await setup();
    await confirmed(id, 3);
    const first = task("Item 1");
    const next = task("Item 2");
    const r = await rig.call(id, "update_todos", { finishedTaskId: first.id, nextUpTaskId: next.id, changes: [{ op: "reword", taskId: next.id, short: "Two", why: "w" }] });
    expect(r.ok).toBe(true);
    expect(state().todos.changeSets.at(-1)).toMatchObject({ finishedTaskId: first.id, nextUpTaskId: next.id, nextUp: "offered" });
    await rig.svc.request({ kind: "next_up_not_now", changeSetId: state().todos.changeSets.at(-1)!.id } as never, LOCAL);
    expect(state().todos.changeSets.at(-1)!.nextUp).toBe("declined");
  });

  test("a finish with nothing to change ends the re-plan wait on finishedTaskId alone", async () => {
    const id = await setup();
    await confirmed(id, 2);
    const first = task("Item 1");
    const ctx = (rig.svc as unknown as { ctx: { mutate(fn: (d: LeadStoreState) => void): Promise<void> } }).ctx;
    await ctx.mutate((d) => {
      d.todos.replanPending = { taskId: first.id, since: Date.now() };
    });
    const r = await rig.call(id, "update_todos", { finishedTaskId: first.id });
    expect(r.ok).toBe(true);
    expect(state().todos.replanPending).toBeUndefined();
    expect(state().todos.changeSets.at(-1)).toMatchObject({ finishedTaskId: first.id, changeIds: [], nextUp: "none" });
  });

  test("nextUpTaskId must be confirmed and free of a pending proposal", async () => {
    const id = await setup();
    await confirmed(id, 3);
    const t = task("Item 3");
    await rig.call(id, "update_todos", { changes: [{ op: "drop", taskId: t.id, why: "w" }] });
    const r = await rig.call(id, "update_todos", { nextUpTaskId: t.id, changes: [{ op: "reword", taskId: task("Item 2").id, short: "Two", why: "w" }] });
    expect(r).toMatchObject({ ok: false, error: { code: "NEEDS_OK" } });
  });
});

describe("start_items", () => {
  async function ready() {
    const id = await setup();
    await confirmed(id, 3);
    await wait();
    return id;
  }
  const start = (id: string, taskId: string, userMessageId: string, quote: string) =>
    rig.call(id, "start_items", { taskIds: [taskId], userMessageId, quote });

  test("starts a confirmed item when the owner's message names it", async () => {
    const id = await ready();
    const t = task("Item 2");
    const said = await chat("go ahead with Item 2");
    const r = await start(id, t.id, said, "go ahead with Item 2");
    expect(r.ok).toBe(true);
    const after = task("Item 2");
    expect(["queued", "working"]).toContain(after.state);
    expect(after.todos!.startedBy).toMatchObject({ kind: "message", userMessageId: said });
  });

  test("a position token names an item too", async () => {
    const id = await ready();
    const said = await chat("do #2 next please");
    expect((await start(id, task("Item 3").id, said, "do #2 next")).ok).toBe(true);
  });

  test("a message that does not name the item is refused unless the owner bound it", async () => {
    const id = await ready();
    const t = task("Item 2");
    const said = await chat("start the next thing");
    expect(await start(id, t.id, said, "start the next thing")).toMatchObject({ ok: false, error: { code: "MESSAGE_NOT_ASKING" } });
    await rig.svc.request({ kind: "rebind_message", userMessageId: said, taskId: t.id } as never, LOCAL);
    expect((await start(id, t.id, said, "start the next thing")).ok).toBe(true);
  });

  test("hints, goals, plan_ok text and a quote missing from the message are not asks", async () => {
    const id = await ready();
    const t = task("Item 2");
    const plan = state().userMessages.find((m) => m.via === "plan_ok" && m.taskId === t.id)!;
    expect(await start(id, t.id, plan.id, "Item 2")).toMatchObject({ ok: false, error: { code: "MESSAGE_NOT_ASKING" } });
    const said = await chat("start Item 2 please");
    expect(await start(id, t.id, said, "something it never said")).toMatchObject({ ok: false, error: { code: "MESSAGE_NOT_ASKING" } });
  });

  test("the owner's pick on the Lead's question card starts the item it names", async () => {
    const id = await ready();
    const t = task("Item 2");
    const about = await chat("start the other ones too");
    const asked = await rig.call(id, "ask_user", {
      aboutMessageIds: [about],
      questions: [{ text: "Which items should start now?", options: [{ label: "Start Item 2 now", recommended: true }, { label: "Wait" }] }],
    });
    expect(asked.ok).toBe(true);
    const row = state().needsYou.find((n) => n.kind === "lead_question" && n.resolvedAt === undefined)!;
    type Ctx = Parameters<typeof answerLeadQuestion>[0];
    await answerLeadQuestion((rig.svc as unknown as { ctx: Ctx }).ctx, "user", { needsYouId: row.id, answers: [{ questionId: "q1", optionId: "a" }] });
    const answer = state().userMessages.find((m) => m.via === "lead_answer")!;
    expect((await start(id, t.id, answer.id, "Start Item 2 now")).ok).toBe(true);
  });

  test("the linked issue's number names an item, unless another open item answers to it", async () => {
    const id = await ready();
    const ctx = (rig.svc as unknown as { ctx: { mutate(fn: (d: LeadStoreState) => void): Promise<void> } }).ctx;
    await ctx.mutate((d) => {
      d.tasks.find((t) => t.title === "Item 2")!.todos!.link = { url: "https://github.com/o/r/issues/344" };
      d.tasks.find((t) => t.title === "Item 3")!.todos!.link = { url: "https://github.com/o/r/issues/1" };
    });
    // Item 3 sits at #2 on the list, and Item 2 at #1, so "#1" is Item 2's position as well as Item 3's issue.
    const ambiguous = await chat("Yes, start #1 now");
    expect(await start(id, task("Item 3").id, ambiguous, "start #1 now")).toMatchObject({ ok: false, error: { code: "MESSAGE_NOT_ASKING" } });
    const said = await chat("Yes, start #344 now");
    expect((await start(id, task("Item 2").id, said, "start #344 now")).ok).toBe(true);
  });

  test("a message older than the owner's OK does not ask", async () => {
    const id = await setup();
    const old = await chat("start Item 2 whenever");
    await wait();
    await confirmed(id, 3);
    expect(await start(id, task("Item 2").id, old, "start Item 2")).toMatchObject({ ok: false, error: { code: "MESSAGE_NOT_ASKING" } });
  });

  test("a suggestion and an unconfirmed item are not startable", async () => {
    const id = await ready();
    await rig.call(id, "update_todos", { changes: [{ op: "suggest", title: "Idea", short: "Idea", why: "w", goals: [{ title: "g", text: "t" }] }] });
    const said = await chat("start Idea now");
    expect(await start(id, task("Idea").id, said, "start Idea")).toMatchObject({ ok: false, error: { code: "NOT_CONFIRMED" } });
  });

  test("an item that already started is refused", async () => {
    const id = await ready();
    const said = await chat("start Item 1 again");
    expect(await start(id, task("Item 1").id, said, "start Item 1")).toMatchObject({ ok: false, error: { code: "TASK_NOT_DRAFT" } });
  });
});

describe("panel actions", () => {
  const seen = (needle: string) => rig.injected.some((l) => l.text.includes(needle));

  test("move marks the item hand-placed and tells the Lead", async () => {
    const id = await setup();
    await confirmed(id, 3);
    await rig.svc.request({ kind: "todo_move", taskId: task("Item 3").id, toPosition: 1 } as never, LOCAL);
    const order = state().tasks.filter((t) => t.state === "draft").sort((a, b) => a.order - b.order).map((t) => t.title);
    expect(order).toEqual(["Item 3", "Item 2"]);
    expect(task("Item 3").todos!.changes.at(-1)).toMatchObject({ kind: "moved", actor: "user_panel" });
    await until(() => seen("moved"), "move event");
  });

  test("drop keeps the row closed, unbinds chat words and keeps the plan_ok", async () => {
    const id = await setup();
    const said = await chat("do thing 1 and do thing 2");
    const planId = String(
      (
        (await rig.call(id, "propose_todos", {
          source: { kind: "chat", userMessageIds: [said] },
          intro: "x",
          items: [item(1, { goals: [{ title: "a", quote: "do thing 1", userMessageId: said, proof: { kind: "report" }, expects: "the report says it is done" }] }), item(2, { goals: [{ title: "b", quote: "do thing 2", userMessageId: said, proof: { kind: "report" }, expects: "the report says it is done" }] })],
          leftOut: [],
        })) as unknown as { result: { planId: string } }
      ).result.planId,
    );
    await confirm(planId);
    const t = task("Item 2");
    await rig.svc.request({ kind: "todo_drop", taskId: t.id } as never, LOCAL);
    const after = state().tasks.find((x) => x.id === t.id)!;
    expect(after).toMatchObject({ state: "cancelled" });
    expect(after.closedAt).toBeDefined();
    expect(after.todos!.dropped).toMatchObject({ by: "user" });
    expect(state().userMessages.filter((m) => m.via === "plan_ok" && m.taskId === t.id)).toHaveLength(1);
    expect(state().userMessages.find((m) => m.id === said)!.alsoTaskIds ?? []).not.toContain(t.id);
    await until(() => seen("dropped"), "drop event");
  });

  test("keep going toggles and tells the Lead", async () => {
    const id = await setup();
    await confirmed(id, 2);
    await rig.svc.request({ kind: "set_keep_going", on: true } as never, LOCAL);
    expect(state().todos.keepGoing).toBe(true);
    await rig.svc.request({ kind: "set_keep_going", on: false } as never, LOCAL);
    expect(state().todos.keepGoing).toBe(false);
    await until(() => seen("keep going"), "keep going event");
  });

  test("a panel action by anyone but the user is refused", async () => {
    const id = await setup();
    await confirmed(id, 2);
    const t = task("Item 2");
    for (const kind of ["todo_move", "todo_drop", "todo_ok", "todo_keep", "suggestion_add", "suggestion_dismiss"]) {
      expect(kind).toBeDefined();
    }
    const { todoDrop, todoMove, todoOk, todoKeep, suggestionAdd, suggestionDismiss, setKeepGoing, nextUpNotNow } = await import("../../src/lead/commands/todos");
    const calls = [
      todoDrop({} as never, "lead", { taskId: t.id }),
      todoMove({} as never, "lead", { taskId: t.id, toPosition: 1 }),
      todoOk({} as never, "lead", { taskId: t.id }),
      todoKeep({} as never, "lead", { taskId: t.id }),
      suggestionAdd({} as never, "lead", { taskId: t.id }),
      suggestionDismiss({} as never, "lead", { taskId: t.id }),
      setKeepGoing({} as never, "lead", { on: true }),
      nextUpNotNow({} as never, "lead", { changeSetId: "x" }),
    ];
    for (const c of calls) await expect(c).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
    expect(id).toBeDefined();
  });
});

describe("keep going", () => {
  test("starts the next ready item once keep going is on, and not before", async () => {
    const id = await setup();
    await confirmed(id, 3);
    expect(task("Item 2").state).toBe("draft");
    await rig.svc.request({ kind: "set_keep_going", on: true } as never, LOCAL);
    await until(() => task("Item 2").state !== "draft", "keep going start");
    expect(task("Item 2").todos!.startedBy).toMatchObject({ kind: "keep_going" });
    expect(id).toBeDefined();
  });

  test("a dropped dependency leaves the queued dependent waiting and says so once", async () => {
    const id = await setup();
    const planId = await propose(id, [item(1), item(2), item(3, { after: [2] })]);
    await confirm(planId);
    await rig.svc.request({ kind: "set_concurrency", concurrency: 3 } as never, LOCAL);
    const [two, three] = [task("Item 2"), task("Item 3")];
    await rig.svc.request({ kind: "start_task", taskId: two.id } as never, LOCAL);
    await rig.svc.request({ kind: "start_task", taskId: three.id } as never, LOCAL);
    expect(task("Item 3").state).toBe("queued");
    await rig.svc.request({ kind: "cancel_task", taskId: two.id, confirmed: true } as never, LOCAL);
    await until(() => task("Item 3").todos!.changes.some((c) => c.kind === "dep_gone"), "dep gone");
    expect(task("Item 3").state).toBe("queued");
    await wait(50);
    expect(task("Item 3").todos!.changes.filter((c) => c.kind === "dep_gone")).toHaveLength(1);
  });

  test("with concurrency 1 a paused task gives its slot to the next one", async () => {
    const id = await setup();
    await confirmed(id, 2);
    await rig.svc.request({ kind: "set_concurrency", concurrency: 1 } as never, LOCAL);
    const first = task("Item 1");
    await until(() => task("Item 1").state === "working", "first working");
    await rig.svc.request({ kind: "start_task", taskId: task("Item 2").id } as never, LOCAL);
    expect(task("Item 2").state).toBe("queued");
    await rig.svc.request({ kind: "pause_task", taskId: first.id } as never, LOCAL);
    await until(() => task("Item 2").state === "working", "second takes the slot");
    expect(id).toBeDefined();
  });
});

describe("keepGoingPicks", () => {
  /** A hand-built state, so the clock and the open cards are exactly what each case says. */
  async function snapshot() {
    const id = await setup();
    await confirmed(id, 3);
    const s = structuredClone(state()) as LeadStoreState;
    s.todos.keepGoing = true;
    return s;
  }
  const ctxOf = (s: LeadStoreState, now = 1e12, available = true) => ({ read: () => s, now: () => now, leadAvailable: () => available }) as never;
  const raise = (s: LeadStoreState, taskId: string | null, over: Record<string, unknown> = {}) =>
    s.needsYou.push({ id: crypto.randomUUID(), taskId, kind: "worker_failed", since: 1, ...over } as never);

  test("returns the ready items in order", async () => {
    const s = await snapshot();
    expect((await keepGoingPicks(ctxOf(s))).map((p) => p.taskId)).toEqual([task("Item 2").id, task("Item 3").id]);
  });

  test("returns nothing when off, when the Lead is not running or unavailable", async () => {
    const s = await snapshot();
    s.todos.keepGoing = false;
    expect(await keepGoingPicks(ctxOf(s))).toEqual([]);
    s.todos.keepGoing = true;
    expect(await keepGoingPicks(ctxOf(s, 1e12, false))).toEqual([]);
    s.lead!.status = "paused";
    expect(await keepGoingPicks(ctxOf(s))).toEqual([]);
  });

  test("holds while the Lead has not ended the turn that was handed the finished task, however late the clock", async () => {
    const s = await snapshot();
    s.todos.replanPending = { taskId: task("Item 1").id, since: 1000 };
    expect(await keepGoingPicks(ctxOf(s, 1000 + 30 * 86_400_000))).toEqual([]);
    delete s.todos.replanPending;
    expect((await keepGoingPicks(ctxOf(s))).length).toBe(2);
  });

  test("a card on another task does not hold it; a card on the item or what it waits for does", async () => {
    const s = await snapshot();
    const [two, three] = [task("Item 2"), task("Item 3")];
    raise(s, null);
    raise(s, task("Item 1").id);
    expect((await keepGoingPicks(ctxOf(s))).map((p) => p.taskId)).toEqual([two.id, three.id]);
    raise(s, two.id);
    expect((await keepGoingPicks(ctxOf(s))).map((p) => p.taskId)).toEqual([three.id]);
    raise(s, three.id, { waitsOn: "lead" });
    expect((await keepGoingPicks(ctxOf(s))).map((p) => p.taskId)).toEqual([three.id]);
  });

  test("a dependency that is not done keeps the item back", async () => {
    const s = await snapshot();
    const three = s.tasks.find((t) => t.title === "Item 3")!;
    three.afterTaskIds = [task("Item 2").id];
    expect((await keepGoingPicks(ctxOf(s))).map((p) => p.taskId)).toEqual([task("Item 2").id]);
  });
});

describe("pure helpers", () => {
  test("a finished task holds keep going only while confirmed items wait, and states the list as facts", async () => {
    const id = await setup();
    await confirmed(id, 2);
    const s = structuredClone(state()) as LeadStoreState;
    const done = s.tasks.find((t) => t.title === "Item 1")!;
    done.finishedAt = 5;
    const waiting = s.tasks.find((t) => t.title === "Item 2")!;
    waiting.afterTaskIds = [done.id];
    const first = onTaskFinishedForTodos(s, done);
    expect(s.todos.replanPending).toEqual({ taskId: done.id, since: 5 });
    expect(first.args).toMatchObject({ t: "Item 1", hold: 1, waited: '"Item 2"' });
    expect(Number(first.args.todos)).toBeGreaterThanOrEqual(1);
    delete s.todos.replanPending;
    // No turn of a paused or down Lead could end the hold, so none is set.
    s.lead!.status = "paused";
    expect(onTaskFinishedForTodos(s, done).args).toMatchObject({ hold: 0 });
    expect(s.todos.replanPending).toBeUndefined();
    s.lead!.status = "running";
    s.lead!.unavailable = { reason: "usage_limit", since: 1 };
    expect(onTaskFinishedForTodos(s, done).args).toMatchObject({ hold: 0 });
    expect(s.todos.replanPending).toBeUndefined();
    delete s.lead!.unavailable;
    s.tasks = s.tasks.filter((t) => t.state !== "draft");
    const second = onTaskFinishedForTodos(s, done);
    expect(second.args).toMatchObject({ todos: 0, hold: 0 });
    expect(s.todos.replanPending).toBeUndefined();
    done.reopenedAfterDone = { at: 1, goalId: "g", userMessageId: "m" };
    expect(LeadStoreStateSchema.safeParse(s).success).toBe(true);
    expect(id).toBeDefined();
  });

  test("renderOkText lists the title and the goals", () => {
    expect(renderOkText({ title: "Fix it", goals: [{ title: "One" }, { title: "Two" }] })).toBe("Fix it\n- One\n- Two");
    expect(renderOkText({ title: "T", goals: [] })).toBe("T");
  });

  test("namesItem matches whole tokens only", () => {
    const it = { title: "Parser cleanup", short: "Parser" };
    expect(namesItem("do the parser next", it, 2)).toBe(true);
    expect(namesItem("do #2 next", it, 2)).toBe(true);
    expect(namesItem("do #22 next", it, 2)).toBe(false);
    expect(namesItem("reparsers are fun", it, 2)).toBe(false);
    expect(namesItem("anything", it, 0)).toBe(false);
  });

  test("a new-branch base survives the taskBaseBranch helper", () => {
    expect(taskBaseBranch({ base: { branch: "feat", by: "lead", at: 1 } } as never)).toBe("feat");
    mkdirSync;
  });
});

describe("what counts as the owner asking", () => {
  test("a cited drop whose words do not name the item waits for the owner's OK", async () => {
    const id = await setup();
    await confirmed(id, 3);
    await wait();
    const said = await chat("thanks, looks good");
    const t = task("Item 3");
    const r = await rig.call(id, "update_todos", { changes: [{ op: "drop", taskId: t.id, why: "not needed" }], userMessageId: said, quote: "looks good" });
    expect(r.ok).toBe(true);
    expect(task("Item 3")).toMatchObject({ state: "draft" });
    expect(task("Item 3").todos!.pending!.drop).toBeDefined();
    const named = await chat("drop Item 3 please");
    const again = await rig.call(id, "update_todos", { changes: [{ op: "drop", taskId: t.id, why: "asked" }], userMessageId: named, quote: "drop Item 3" });
    expect(again.ok).toBe(true);
    const dropped = state().tasks.find((x) => x.id === t.id)!;
    expect(dropped.state).toBe("cancelled");
    expect(dropped.todos!.dropped).toMatchObject({ by: "user", userMessageId: named });
  });

  test("a title or position the Lead changed after the owner wrote does not name an item", async () => {
    const id = await setup();
    await confirmed(id, 3);
    await wait();
    const said = await chat("go on with the cleanup and #1");
    await wait();
    const t = task("Item 3");
    await rig.call(id, "update_todos", { changes: [{ op: "reword", taskId: t.id, title: "cleanup", short: "cleanup", why: "w" }] });
    const start = (quote: string, taskId = t.id) => rig.call(id, "start_items", { taskIds: [taskId], userMessageId: said, quote });
    expect(await start("go on with the cleanup")).toMatchObject({ ok: false, error: { code: "MESSAGE_NOT_ASKING" } });
    await rig.call(id, "update_todos", { changes: [{ op: "move", taskId: t.id, toPosition: 1, why: "w" }] });
    expect(await start("and #1")).toMatchObject({ ok: false, error: { code: "MESSAGE_NOT_ASKING" } });
    expect(task("cleanup").state).toBe("draft");
  });

  test("a chat plan with one message binds it even when a goal names no message", async () => {
    const id = await setup();
    const said = await chat("please do thing 1 soon");
    const r = await rig.call(id, "propose_todos", {
      source: { kind: "chat", userMessageIds: [said] },
      intro: "x",
      items: [item(1, { goals: [{ title: "a", quote: "do thing 1", proof: { kind: "report" }, expects: "the report says it is done" }] })],
      leftOut: [],
    });
    expect(r.ok).toBe(true);
    await confirm(String(((r as any).result as { planId: string }).planId));
    expect(state().userMessages.find((m) => m.id === said)!.taskId).toBe(task("Item 1").id);
  });
});

describe("changes to a confirmed item need the owner's own words about it", () => {
  const goalsFor = (quote: string) => [{ title: "Rewrite it", quote, proof: { kind: "report" }, expects: "the report says it is done" }];

  test("a newer chat line that does not name the item cannot change its scope, split it or merge it away", async () => {
    const id = await setup();
    await confirmed(id, 3);
    await wait();
    const said = await chat("thanks, looks good");
    const t2 = task("Item 2");
    const t3 = task("Item 3");
    const scope = await rig.call(id, "update_todos", {
      changes: [{ op: "change_scope", taskId: t2.id, goals: goalsFor("looks good"), why: "w" }],
      userMessageId: said,
      quote: "looks good",
    });
    expect(scope.ok).toBe(true);
    expect(task("Item 2").todos!.needsOk).toBeDefined();
    expect(task("Item 2").goals.map((g) => g.title)).toEqual(["Do 2"]);
    await rig.svc.request({ kind: "todo_keep", taskId: t2.id } as never, LOCAL);

    const split = await rig.call(id, "update_todos", {
      changes: [{
        op: "split",
        taskId: t2.id,
        into: [
          { title: "A", short: "A", goals: goalsFor("looks good") },
          { title: "B", short: "B", goals: goalsFor("thanks") },
        ],
        why: "w",
      }],
      userMessageId: said,
      quote: "looks good",
    });
    expect(split.ok).toBe(true);
    expect(task("Item 2").todos!.needsOk).toBeDefined();

    const merge = await rig.call(id, "update_todos", {
      changes: [{ op: "merge", taskIds: [t3.id, t2.id], into: { title: "M", short: "M", goals: goalsFor("thanks") }, why: "w" }],
      userMessageId: said,
      quote: "thanks",
    });
    expect(merge.ok).toBe(true);
    expect(task("Item 2").state).toBe("draft");
    expect(task("Item 3").state).toBe("draft");
    expect(task("Item 2").todos!.dropped).toBeUndefined();
  });
});

describe("an OK is tied to what the owner looked at", () => {
  test("todo_ok with a stale digest is refused and changes nothing", async () => {
    const id = await setup();
    await confirmed(id, 3);
    const t = task("Item 2");
    await rig.call(id, "update_todos", { changes: [{ op: "change_scope", taskId: t.id, goals: [{ title: "Rewrite", quote: "do thing 2", proof: { kind: "report" }, expects: "the report says it is done" }], why: "w" }] });
    const seen = draftDigest(task("Item 2"));
    await rig.call(id, "update_todos", { changes: [{ op: "change_scope", taskId: t.id, goals: [{ title: "Rewrite again", quote: "do thing 2", proof: { kind: "report" }, expects: "the report says it is done" }], why: "w" }] });
    await expect(rig.svc.request({ kind: "todo_ok", taskId: t.id, digest: seen } as never, LOCAL)).rejects.toMatchObject({ code: "DRAFT_CHANGED" });
    expect(task("Item 2").todos!.needsOk).toBeDefined();
    expect(task("Item 2").todos!.pending!.goals![0]!.title).toBe("Rewrite again");
    await rig.svc.request({ kind: "todo_ok", taskId: t.id, digest: draftDigest(task("Item 2")) } as never, LOCAL);
    expect(task("Item 2").todos!.needsOk).toBeUndefined();
  });
});

describe("the owner's own words about an item still change it at once", () => {
  const goal = (quote: string) => [{ title: quote, quote, proof: { kind: "report" }, expects: "the report says it is done" }];

  test("naming the item in chat changes its scope, splits it or merges it with no OK", async () => {
    const id = await setup();
    await confirmed(id, 5, (n) => (n === 5 ? { goals: goal("run bun test please") } : {}));
    await wait();
    const scopeMsg = await chat("for Item 2 also run bun test");
    const scope = await rig.call(id, "update_todos", {
      changes: [{ op: "change_scope", taskId: task("Item 2").id, goals: goal("for Item 2 also run bun test"), why: "asked" }],
      userMessageId: scopeMsg,
      quote: "for Item 2",
    });
    expect(scope.ok).toBe(true);
    expect(task("Item 2").todos!.needsOk).toBeUndefined();
    expect(task("Item 2").goals.map((g) => g.title)).toEqual(["for Item 2 also run bun test"]);
    expect(task("Item 2").todos!.changes.at(-1)).toMatchObject({ actor: "user_chat", userMessageId: scopeMsg });

    const splitMsg = await chat("split Item 3 into write the parser and write the printer");
    const split = await rig.call(id, "update_todos", {
      changes: [{
        op: "split",
        taskId: task("Item 3").id,
        into: [
          { title: "Parser", short: "Parser", goals: goal("write the parser") },
          { title: "Printer", short: "Printer", goals: goal("write the printer") },
        ],
        why: "asked",
      }],
      userMessageId: splitMsg,
      quote: "split Item 3",
    });
    expect(split.ok).toBe(true);
    expect(task("Parser").todos!.needsOk).toBeUndefined();
    expect(task("Printer").todos!.confirmed).toBeDefined();

    const mergeMsg = await chat("merge Item 4 and Item 5 into do both together");
    const four = task("Item 4").id;
    const five = task("Item 5").id;
    const merge = await rig.call(id, "update_todos", {
      changes: [{ op: "merge", taskIds: [four, five], into: { title: "Both", short: "Both", goals: goal("do both together") }, why: "asked" }],
      userMessageId: mergeMsg,
      quote: "merge Item 4 and Item 5",
    });
    expect(merge.ok).toBe(true);
    expect(state().tasks.find((t) => t.id === four)).toMatchObject({ title: "Both", state: "draft" });
    expect(state().tasks.find((t) => t.id === five)!.todos!.dropped).toMatchObject({ by: "user", userMessageId: mergeMsg });
  });
});

describe("an item the Lead added that the owner has not OK'd yet", () => {
  async function added(id: string): Promise<LeadTask> {
    const said = await chat("please add the extra work");
    const r = await rig.call(id, "update_todos", {
      changes: [{ op: "add", title: "Extra", short: "Extra", goals: goal("add the extra work"), why: "asked" }],
      userMessageId: said,
      quote: "add the extra work",
    });
    if (!r.ok) throw new Error(`add refused: ${JSON.stringify(r.error)}`);
    return task("Extra");
  }
  const goal = (quote: string) => [{ title: quote, quote, proof: { kind: "report" }, expects: "the report says it is done" }];

  test("splits into parts that still need the owner's OK, placed beside it", async () => {
    const id = await setup();
    await confirmed(id, 3);
    const extra = await added(id);
    const r = await rig.call(id, "update_todos", {
      changes: [{
        op: "split",
        taskId: extra.id,
        into: [
          { title: "Extra one", short: "Extra one", goals: goal("add the extra work") },
          { title: "Extra two", short: "Extra two", goals: goal("add the extra work") },
        ],
        why: "too big",
      }],
    });
    expect(r).toMatchObject({ ok: true });
    const two = task("Extra two");
    expect(two.todos).toMatchObject({ source: "lead" });
    expect(two.todos!.confirmed).toBeUndefined();
    expect(two.todos!.changes.at(-1)).toMatchObject({ actor: "lead" });
    const order = state().tasks.filter((t) => t.state === "draft" && t.closedAt === undefined).sort((a, b) => a.order - b.order).map((t) => t.title);
    expect(order.indexOf("Extra two")).toBe(order.indexOf("Extra one") + 1);
  });

  test("a scope change citing words that do not name it is the Lead's, not the owner's", async () => {
    const id = await setup();
    await confirmed(id, 2);
    const extra = await added(id);
    await wait();
    const said = await chat("thanks, looks good");
    const r = await rig.call(id, "update_todos", {
      changes: [{ op: "change_scope", taskId: extra.id, goals: goal("looks good"), why: "w" }],
      userMessageId: said,
      quote: "looks good",
    });
    expect(r.ok).toBe(true);
    const after = task("Extra");
    expect(after.todos!.changes.at(-1)).toMatchObject({ actor: "lead" });
    expect(after.todos!.changes.at(-1)!.userMessageId).toBeUndefined();
    expect(after.goals.map((g) => g.sourceMessageId)).toEqual([extra.firstMessageId]);
  });
});

describe("a plan made from one chat message", () => {
  const N = 30;
  const numbers = Array.from({ length: N }, (_, i) => i + 1);
  const chatPlan = (said: string) => ({
    source: { kind: "chat", userMessageIds: [said] },
    intro: "Here is the plan.",
    leftOut: [],
    items: numbers.map((n) => item(n, { goals: [{ title: `Do ${n}`, quote: `do thing ${n},`, userMessageId: said, proof: { kind: "report" }, expects: "the report says it is done" }] })),
  });
  const ask = () => chat(`Please ${numbers.map((n) => `do thing ${n},`).join(" ")} thanks.`);
  const message = (id: string) => state().userMessages.find((m) => m.id === id)!;
  async function proposed(id: string, said: string): Promise<string> {
    const r = await rig.call(id, "propose_todos", chatPlan(said));
    if (!r.ok) throw new Error(JSON.stringify(r.error));
    return String((r as unknown as { result: { planId: string } }).result.planId);
  }

  test("links every item to it, so the last one can be worked on like the first", async () => {
    const id = await setup();
    const said = await ask();
    await confirm(await proposed(id, said));
    expect(numbers.filter((n) => !citesTask(message(said), task(`Item ${n}`).id))).toEqual([]);

    const last = task(`Item ${N}`).id;
    const more = await chat("Add a changelog line to every one of them.");
    for (const n of [1, 2, 3, 4, 5, 6, 7, N]) {
      const r = await rig.call(id, "add_goal", {
        taskId: task(`Item ${n}`).id, title: "Changelog", quote: "Add a changelog line", userMessageId: more, proof: { kind: "report" }, expects: "the line",
      });
      expect(r.ok).toBe(true);
    }
    expect((await rig.call(id, "record_decision", { taskId: last, text: `Do thing ${N}`, quote: `do thing ${N}`, userMessageId: said })).ok).toBe(true);
  });

  test("moving the message away keeps every item the user confirmed", async () => {
    const id = await setup();
    const { taskId } = await draftTask(rig, id);
    const said = await ask();
    await confirm(await proposed(id, said));
    const waiting = numbers.filter((n) => task(`Item ${n}`).state === "draft");
    expect(waiting.length).toBeGreaterThan(6);
    await rig.svc.request({ kind: "rebind_message", userMessageId: said, taskId } as never, LOCAL);
    expect(waiting.filter((n) => task(`Item ${n}`).state !== "draft")).toEqual([]);
    expect(message(said)).toMatchObject({ taskId, binding: "user_rebind" });
  });

  test("Try again on a later message keeps a part split from a confirmed item", async () => {
    const id = await setup();
    await confirm(await proposed(id, await ask()));
    const whole = task(`Item ${N}`);
    const words = await chat(`split Item ${N} into write the parser and write the printer`);
    const part = (title: string, quote: string) => ({ title, short: title, goals: [{ title, quote, userMessageId: words, proof: { kind: "report" }, expects: "the report says it is done" }] });
    const split = await rig.call(id, "update_todos", {
      changes: [{ op: "split", taskId: whole.id, into: [part("Parser", "write the parser"), part("Printer", "write the printer")], why: "asked" }],
      userMessageId: words,
      quote: `split Item ${N}`,
    });
    expect(split.ok).toBe(true);
    const printer = task("Printer");
    expect(printer.todos!.confirmed).toBeDefined();
    const later = await chat("and print in colour");
    expect((await rig.call(id, "triage_message", { userMessageId: later, outcome: "follow_up", taskIds: [printer.id] })).ok).toBe(true);
    await rig.svc.request({ kind: "not_this", userMessageId: later } as never, LOCAL);
    expect(message(later).taskId).toBeNull();
    expect(state().tasks.find((t) => t.id === printer.id)).toMatchObject({ state: "draft" });
  });

  test("a message the user put on a task is refused, and left there when they do it while the plan waits", async () => {
    const id = await setup();
    const { taskId } = await draftTask(rig, id);
    const said = await ask();
    const planId = await proposed(id, said);
    await rig.svc.request({ kind: "rebind_message", userMessageId: said, taskId } as never, LOCAL);
    const again = await rig.call(id, "propose_todos", chatPlan(said));
    expect(again).toMatchObject({ ok: false, error: { code: "MESSAGE_NOT_BOUND" } });
    await confirm(planId);
    expect(task("Item 1")).toBeDefined();
    expect(message(said)).toMatchObject({ taskId, binding: "user_rebind" });
    expect(message(said).alsoTaskIds).toBeUndefined();
  });
});
