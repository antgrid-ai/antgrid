import { afterEach, describe, expect, test } from "bun:test";
import { writeFileSync } from "node:fs";
import { join } from "node:path";
import { linkKey } from "../../src/lead/commands/todos";
import { LeadRequestReplay, type LeadResultBody } from "../../src/lead/core-binding";
import { LeadPushPlanner } from "../../src/lead/push";
import type { ComposedPush } from "../../src/push/compose";
import { LOCAL, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ISSUE = "https://tracker.example.com/acme/app/issues/42";
const ISSUE_2 = "https://tracker.example.com/acme/app/issues/43";

const item = (n: number, over: Record<string, unknown> = {}) => ({
  title: `Issue ${n}`,
  short: `Is${n}`,
  orderNote: "",
  after: [] as number[],
  link: { url: `https://tracker.example.com/acme/app/issues/${41 + n}`, label: `ACME-${41 + n}` },
  goals: [{ title: `Fix ${n}`, quote: `the issue says fix ${n}`, proof: { kind: "report" }, expects: "the report says it is fixed" }],
  ...over,
});

const trackerPlan = (items: unknown[], over: Record<string, unknown> = {}) => ({
  source: { kind: "tracker", name: "Linear" },
  intro: "Here is what Linear has.",
  items,
  leftOut: [],
  ...over,
});

const state = () => rig.svc.state();
const task = (title: string) => state().tasks.find((t) => t.title === title)!;

async function chat(text: string): Promise<string> {
  const said = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  return String(said.messageId);
}

async function asked(): Promise<{ askedBy: string; askedQuote: string }> {
  return { askedBy: await chat("please import my open Linear issues"), askedQuote: "import my open Linear issues" };
}

async function importPlan(id: string, items: unknown[]): Promise<string> {
  const r = await rig.call(id, "propose_todos", trackerPlan(items, await asked()));
  if (!r.ok) throw new Error(`propose refused: ${JSON.stringify(r.error)}`);
  return String(((r as any).result as { planId: string }).planId);
}

const confirm = (planId: string) => rig.svc.request({ kind: "confirm_plan", planId } as never, LOCAL);

describe("importing from a tracker", () => {
  test("is refused without the user's words asking for it", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    expect(await rig.call(id, "propose_todos", trackerPlan([item(1)]))).toMatchObject({ ok: false, error: { code: "NOT_ASKED" } });
    const said = await chat("what is in Linear?");
    const wrong = await rig.call(id, "propose_todos", trackerPlan([item(1)], { askedBy: said, askedQuote: "import everything" }));
    expect(wrong).toMatchObject({ ok: false, error: { code: "NOT_ASKED" } });
    expect(await rig.call(id, "propose_todos", trackerPlan([item(1)], { askedBy: said }))).toMatchObject({ ok: false, error: { code: "NOT_ASKED" } });
  });

  test("requires a link on every item", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const r = await rig.call(id, "propose_todos", trackerPlan([item(1, { link: undefined })], await asked()));
    expect(r).toMatchObject({ ok: false, error: { code: "INVALID_ARGUMENT" } });
  });

  test("keeps the plan as the user's words allow, and shows the link and source on the plan", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const planId = await importPlan(id, [item(1), item(2)]);
    const plan = state().todos.plans.find((p) => p.id === planId)!;
    expect(plan.source).toEqual({ kind: "tracker", name: "Linear" });
    expect(plan.items[0]!.link).toMatchObject({ url: ISSUE, label: "ACME-42" });
    expect(state().tasks).toHaveLength(0);
  });

  test("a goal quote on a tracker item is not checked against any message", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const planId = await importPlan(id, [item(1, { goals: [{ title: "g", quote: "words only the issue holds", proof: { kind: "report" }, expects: "the report says it is fixed" }] })]);
    expect(planId).toBeString();
  });

  test("confirming copies the link into each draft and records each url as imported", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const planId = await importPlan(id, [item(1), item(2, { after: [1] })]);
    await confirm(planId);
    expect(task("Issue 1").todos!.link).toMatchObject({ url: ISSUE });
    expect(task("Issue 2").todos!.link).toMatchObject({ url: ISSUE_2 });
    expect(state().todos.imports.map((x) => x.url)).toEqual([ISSUE, ISSUE_2]);
    expect(state().todos.imports.every((x) => x.path === undefined && x.planId === planId)).toBe(true);
  });

  test("the same issue is refused again however its address is spelled", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await confirm(await importPlan(id, [item(1)]));
    for (const url of [ISSUE, `${ISSUE}/`, "https://TRACKER.example.com/acme/app/issues/42#comment-9", `${ISSUE}/#x`]) {
      const r = await rig.call(id, "propose_todos", trackerPlan([item(1, { link: { url } })], await asked()));
      expect(r).toMatchObject({ ok: false, error: { code: "ALREADY_IMPORTED" } });
    }
    const other = await rig.call(id, "propose_todos", trackerPlan([item(3, { link: { url: "https://tracker.example.com/acme/app/issues/99" } })], await asked()));
    expect(other.ok).toBe(true);
  });

  test("two items of one plan cannot share an issue", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const r = await rig.call(id, "propose_todos", trackerPlan([item(1), item(2, { link: { url: `${ISSUE}/` } })], await asked()));
    expect(r).toMatchObject({ ok: false, error: { code: "ALREADY_IMPORTED" } });
  });

  test("a link on a file plan is held to the same rule", async () => {
    rig = makeRig();
    writeFileSync(join(rig.repo, "TODO.md"), "- fix 1\n");
    const id = await openLeadRow(rig);
    const goals = [{ title: "g", quote: "fix 1", proof: { kind: "report" }, expects: "the report says it is fixed" }];
    const plan = { source: { kind: "file", path: "TODO.md" }, intro: "x", items: [item(1, { goals })], leftOut: [] };
    const first = await rig.call(id, "propose_todos", plan);
    expect(first.ok).toBe(true);
    await confirm(String(((first as any).result as { planId: string }).planId));
    const again = await rig.call(id, "propose_todos", trackerPlan([item(1)], await asked()));
    expect(again).toMatchObject({ ok: false, error: { code: "ALREADY_IMPORTED" } });
  });

  test("an issue whose item has started is refused again from the imports list alone", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await confirm(await importPlan(id, [item(1)]));
    if (task("Issue 1").state === "draft") await rig.svc.request({ kind: "start_task", taskId: task("Issue 1").id } as never, LOCAL);
    // No open item holds the link any more, so only the imports list can refuse it.
    expect(task("Issue 1").state).not.toBe("draft");
    const r = await rig.call(id, "propose_todos", trackerPlan([item(1, { title: "Again" })], await asked()));
    expect(r).toMatchObject({ ok: false, error: { code: "ALREADY_IMPORTED" } });
  });

  test("a large tracker plan pushes neither an imported file nor its own links out of the imports", async () => {
    rig = makeRig();
    writeFileSync(join(rig.repo, "TODO.md"), "- fix 1\n");
    const id = await openLeadRow(rig);
    const goals = [{ title: "g", quote: "fix 1", proof: { kind: "report" }, expects: "the report says it is fixed" }];
    const filePlan = { source: { kind: "file", path: "TODO.md" }, intro: "x", items: [item(0, { goals, link: undefined })], leftOut: [] };
    const first = await rig.call(id, "propose_todos", filePlan);
    await confirm(String(((first as any).result as { planId: string }).planId));
    const many = Array.from({ length: 25 }, (_, k) => item(k + 1));
    await confirm(await importPlan(id, many));
    const imports = state().todos.imports;
    expect(imports.filter((x) => x.path !== undefined)).toHaveLength(1);
    expect(imports.filter((x) => x.url !== undefined)).toHaveLength(25);
    expect(imports.some((x) => x.url === ISSUE)).toBe(true);
    expect(await rig.call(id, "propose_todos", filePlan)).toMatchObject({ ok: false, error: { code: "ALREADY_IMPORTED" } });
  });

  test("an issue that lands on the list while the plan waits is refused at the OK", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const planId = await importPlan(id, [item(1)]);
    const said = await chat("please add the checkout bug from Linear");
    const add = await rig.call(id, "update_todos", {
      userMessageId: said,
      quote: "add the checkout bug",
      changes: [{ op: "add", title: "Checkout", short: "Checkout", link: { url: ISSUE }, goals: [{ title: "g", quote: "add the checkout bug", proof: { kind: "report" }, expects: "the report says it is fixed" }], why: "asked" }],
    });
    expect(add.ok).toBe(true);
    await expect(confirm(planId)).rejects.toMatchObject({ code: "ALREADY_IMPORTED" });
    expect(state().tasks.filter((t) => t.todos?.link?.url === ISSUE)).toHaveLength(1);
    expect(state().todos.plans.find((p) => p.id === planId)!.status).toBe("waiting");
  });

  test("a goal marked as needing a file keeps the mark through the plan and the draft", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const goals = [{ title: "g", quote: "q", needsEvidence: true, proof: { kind: "report" }, expects: "the report names the log" }];
    await confirm(await importPlan(id, [item(1, { goals })]));
    expect(task("Issue 1").goals[0]!.needsEvidence).toBe(true);
  });
});

describe("update_todos with a link", () => {
  test("add lands the link on the new item and refuses an issue already on the list", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await confirm(await importPlan(id, [item(1)]));
    const said = await chat("please add the checkout bug from Linear");
    const add = (link: { url: string }) =>
      rig.call(id, "update_todos", {
        userMessageId: said,
        quote: "add the checkout bug",
        changes: [{ op: "add", title: "Checkout", short: "Checkout", link, goals: [{ title: "g", quote: "add the checkout bug", proof: { kind: "report" }, expects: "the report says it is fixed" }], why: "asked" }],
      });
    expect(await add({ url: ISSUE })).toMatchObject({ ok: false, error: { code: "ALREADY_IMPORTED" } });
    expect((await add({ url: "https://tracker.example.com/acme/app/issues/7" })).ok).toBe(true);
    expect(task("Checkout").todos!.link).toMatchObject({ url: "https://tracker.example.com/acme/app/issues/7" });
  });

  test("change_scope on a confirmed item waits for the OK, and the OK brings the link", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await confirm(await importPlan(id, [item(1), item(2)]));
    const target = task("Issue 2");
    const said = await chat("please look at issue 2 again");
    const r = await rig.call(id, "update_todos", {
      userMessageId: said,
      quote: "look at issue 2 again",
      changes: [
        {
          op: "change_scope",
          taskId: target.id,
          link: { url: "https://tracker.example.com/acme/app/issues/500" },
          goals: [{ title: "g", quote: "the issue says fix 2", proof: { kind: "report" }, expects: "the report says it is fixed", needsEvidence: true }],
          why: "new link",
        },
      ],
    });
    expect(r.ok).toBe(true);
    expect(task("Issue 2").todos!.link!.url).toBe(ISSUE_2);
    await rig.svc.request({ kind: "todo_ok", taskId: target.id } as never, LOCAL);
    expect(task("Issue 2").todos!.link!.url).toBe("https://tracker.example.com/acme/app/issues/500");
    expect(task("Issue 2").goals[0]!.needsEvidence).toBe(true);
  });

  test("the OK of a proposed link is refused when another item took that issue meanwhile", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await confirm(await importPlan(id, [item(1), item(2)]));
    const target = task("Issue 2");
    const NEW = "https://tracker.example.com/acme/app/issues/500";
    const said = await chat("please look at issue 2 again");
    const scope = await rig.call(id, "update_todos", {
      userMessageId: said,
      quote: "look at issue 2 again",
      changes: [{ op: "change_scope", taskId: target.id, link: { url: NEW }, goals: [{ title: "g", quote: "the issue says fix 2", proof: { kind: "report" }, expects: "x done" }], why: "w" }],
    });
    expect(scope.ok).toBe(true);
    const asks = await chat("please add the checkout bug from Linear");
    const add = await rig.call(id, "update_todos", {
      userMessageId: asks,
      quote: "add the checkout bug",
      changes: [{ op: "add", title: "Checkout", short: "Checkout", link: { url: NEW }, goals: [{ title: "g", quote: "add the checkout bug", proof: { kind: "report" }, expects: "the report says it is fixed" }], why: "asked" }],
    });
    expect(add.ok).toBe(true);
    await expect(rig.svc.request({ kind: "todo_ok", taskId: target.id } as never, LOCAL)).rejects.toMatchObject({ code: "ALREADY_IMPORTED" });
    expect(task("Issue 2").todos!.link!.url).toBe(ISSUE_2);
  });

  test("change_scope refuses a link another item already holds", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await confirm(await importPlan(id, [item(1), item(2)]));
    const said = await chat("please look at issue 2 again");
    const r = await rig.call(id, "update_todos", {
      userMessageId: said,
      quote: "look at issue 2 again",
      changes: [{ op: "change_scope", taskId: task("Issue 2").id, link: { url: ISSUE }, goals: [{ title: "g", quote: "issue 2", proof: { kind: "report" }, expects: "x done" }], why: "w" }],
    });
    expect(r).toMatchObject({ ok: false, error: { code: "ALREADY_IMPORTED" } });
  });
});

describe("the words a linked task's worker is told", () => {
  const firstText = () => rig.injected.filter((l) => l.kind === "lead-instruction").map((l) => l.text).at(-1)!;

  async function startOn(id: string, taskId: string): Promise<string> {
    if (state().tasks.find((t) => t.id === taskId)!.state === "draft") await rig.svc.request({ kind: "start_task", taskId } as never, LOCAL);
    const r = await rig.call(id, "start_worker", { taskId, tool: "claude-code", name: "Fixer", instruction: "Fix it." });
    if (!r.ok) throw new Error(`start_worker refused: ${JSON.stringify(r)}`);
    return firstText();
  }

  test("an issue's own goals are labelled as the issue's", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    await confirm(await importPlan(id, [item(1)]));
    expect(await startOn(id, task("Issue 1").id)).toContain('From the issue: "the issue says fix 1"');
  });

  test("the user's own words on a linked item stay the user's", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const said = await chat("please add the checkout bug from Linear, it must also log the order id");
    const add = await rig.call(id, "update_todos", {
      userMessageId: said,
      quote: "add the checkout bug",
      changes: [{
        op: "add", title: "Checkout", short: "Checkout", link: { url: "https://tracker.example.com/acme/app/issues/7" },
        goals: [{ title: "Log it", quote: "it must also log the order id", proof: { kind: "report" }, expects: "the report shows the order id logged" }], why: "asked",
      }],
    });
    expect(add.ok).toBe(true);
    await rig.svc.request({ kind: "todo_ok", taskId: task("Checkout").id } as never, LOCAL);
    const text = await startOn(id, task("Checkout").id);
    expect(text).toContain("Issue: https://tracker.example.com/acme/app/issues/7.");
    expect(text).toContain('The user\'s words: "it must also log the order id"');
    expect(text).not.toContain("From the issue");
  });
});

describe("linkKey", () => {
  test("ignores host case, a trailing slash and a fragment, and keeps the query", () => {
    expect(linkKey("https://Tracker.Example.com/a/b/#frag")).toBe("https://tracker.example.com/a/b");
    expect(linkKey("https://tracker.example.com/a/b?id=1")).toBe("https://tracker.example.com/a/b?id=1");
    expect(linkKey("https://tracker.example.com/")).toBe("https://tracker.example.com");
  });
});

describe("a request replay", () => {
  test.each(["get_evidence", "get_answer"])("never holds a %s reply", async (kind) => {
    const replay = new LeadRequestReplay();
    let runs = 0;
    const fn = async (): Promise<LeadResultBody> => ({ ok: true, result: { n: ++runs } });
    await replay.run("c", "r1", fn, kind);
    await replay.run("c", "r1", fn, kind);
    expect(runs).toBe(2);
    await replay.run("c", "r2", fn, "get_task");
    await replay.run("c", "r2", fn, "get_task");
    expect(runs).toBe(3);
  });
});

describe("the done push of a task without a branch", () => {
  test("reads like a report-only task's", async () => {
    const wire = { quiet: false, lead: { sessionId: "L" }, tasks: [{ id: "T1", title: "Look at the cache", state: "working", doneSummary: "3 findings" }], approvals: [], needsYou: [], todos: { items: [] }, at: Date.now() } as any;
    let listener: (() => void) | null = null;
    const sent: ComposedPush[] = [];
    const planner = new LeadPushPlanner({
      api: {
        wire: () => wire,
        state: () => ({ tasks: wire.tasks, approvals: [], needsYou: [], goals: [] }) as never,
        onChange: (fn: () => void) => {
          listener = fn;
          return () => { listener = null; };
        },
      } as never,
      projectLabel: () => "antgrid",
      send: (c) => sent.push(c),
    });
    planner.seed();
    wire.tasks[0].noBranch = true;
    wire.tasks[0].state = "done";
    (listener as (() => void) | null)?.();
    await Promise.resolve();
    await Promise.resolve();
    expect(sent[0]!.body).toBe("3 findings. Tap to read them.");
  });
});

describe("a quote the user's own message holds", () => {
  test("an imported goal quoting the user's message is told as theirs, the issue's other goals stay the issue's", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const said = await chat("import my Linear issue, and make sure it also logs the order id");
    const r = await rig.call(id, "propose_todos", trackerPlan([item(1, {
      goals: [
        { title: "Log it", quote: "it also logs the order id", userMessageId: said, proof: { kind: "report" }, expects: "the report shows the order id logged" },
        { title: "Fix it", quote: "the issue says fix 1", proof: { kind: "report" }, expects: "the report says it is fixed" },
      ],
    })], { askedBy: said, askedQuote: "import my Linear issue" }));
    expect(r.ok).toBe(true);
    await confirm(String(((r as any).result as { planId: string }).planId));
    const t = task("Issue 1");
    expect(t.goals.map((g) => g.fromIssue)).toEqual([undefined, true]);
  });

  test("a userMessageId whose message does not hold the quote does not make it the user's", async () => {
    rig = makeRig();
    const id = await openLeadRow(rig);
    const said = await chat("import my Linear issue");
    const r = await rig.call(id, "propose_todos", trackerPlan([item(1, {
      goals: [{ title: "Fix it", quote: "words only the issue holds", userMessageId: said, proof: { kind: "report" }, expects: "the report says it is fixed" }],
    })], { askedBy: said, askedQuote: "import my Linear issue" }));
    expect(r.ok).toBe(true);
    await confirm(String(((r as any).result as { planId: string }).planId));
    expect(task("Issue 1").goals[0]!.fromIssue).toBe(true);
  });
});
