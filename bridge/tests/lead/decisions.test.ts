import { afterEach, expect, test } from "bun:test";
import { answerWorkerQuestion } from "../../src/lead/commands/questions";
import { liveDecisionsFor, workersToSync } from "../../src/lead/decisions";
import { syncWorkerDecisions } from "../../src/lead/commands/decisions";
import { renderWorkerDecisionsUpdate } from "../../src/lead/templates";
import type { LeadCtx } from "../../src/lead/service";
import { LOCAL, draftTask, makeRig, openLeadRow, working, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const ctxOf = (r: Rig) => (r.svc as unknown as { ctx: LeadCtx }).ctx;
const decisions = () => rig.svc.state().decisions;
const live = () => decisions().filter((d) => d.state === "live");
const errorCode = (r: { ok: boolean } & Record<string, unknown>): string | undefined =>
  r.ok ? undefined : (r.error as { code: string }).code;

async function say(text: string): Promise<string> {
  const said = await rig.svc.request({ kind: "say", text } as never, LOCAL);
  return String(said.messageId);
}

const record = (leadId: string, body: Record<string, unknown>) => rig.call(leadId, "record_decision", body);

async function started() {
  rig = makeRig();
  const w = await working(rig);
  const msg = await say("Use postgres for storage. Keep the old API. Do not touch the billing code.");
  return { ...w, msg };
}

test("a decision quotes the user's words, is stored live for its task and says who it reaches", async () => {
  const { id, taskId, msg } = await started();
  const r = await record(id, { taskId, text: "Storage is postgres", quote: "Use postgres for storage", userMessageId: msg });
  expect(r).toMatchObject({ ok: true, result: { state: "live", scope: "task", taskId, unused: false } });
  expect(live()).toHaveLength(1);
  expect(live()[0]).toMatchObject({ quote: "Use postgres for storage", sourceMessageId: msg, scopeBy: "lead", taskId });
  expect(liveDecisionsFor(rig.svc.state(), taskId)).toHaveLength(1);
});

test("a quote that is not the user's, or a decision the quote does not say, is refused", async () => {
  const { id, taskId, msg } = await started();
  const cases: [Record<string, unknown>, string][] = [
    [{ text: "Storage is postgres", quote: "Use mysql for storage", userMessageId: msg }, "QUOTE_NOT_FOUND"],
    [{ text: "Use Redis", quote: "Keep the old API", userMessageId: msg }, "QUOTE_NOT_FOUND"],
    [{ text: "ok, do it", quote: "Do not touch", userMessageId: msg }, "QUOTE_NOT_FOUND"],
    [{ text: "Storage is postgres", quote: "Use postgres", userMessageId: "nope" }, "UNKNOWN_MESSAGE"],
    [{ text: "Storage is postgres", quote: "Use postgres", userMessageId: msg, why: { quote: "never said", userMessageId: msg } }, "QUOTE_NOT_FOUND"],
  ];
  for (const [body, expected] of cases) {
    expect(errorCode((await record(id, { taskId, ...body })) as never)).toBe(expected);
  }
  expect(decisions()).toHaveLength(0);
});

test("the owner's answer to an agent's question can be the source", async () => {
  const { id, taskId, workerId } = await started();
  rig.svc.onWorkerQuestion(workerId, { questionId: "q1", kind: "single_select", prompt: "Which cache?", options: [{ id: "0", label: "Use Redis" }, { id: "1", label: "Use memory" }] });
  const { until } = await import("./support");
  await until(() => rig.svc.state().needsYou.some((n) => n.kind === "worker_question" && n.resolvedAt === undefined), "the question");
  const ny = rig.svc.state().needsYou.find((n) => n.kind === "worker_question")!;
  await answerWorkerQuestion(ctxOf(rig), "user", ny, { optionIds: ["0"] });
  const answered = rig.svc.state().userMessages.find((m) => m.via === "answer")!;
  const r = await record(id, { taskId, text: "Cache with Redis", quote: "Use Redis", userMessageId: answered.id });
  expect(r.ok).toBe(true);
});

test("the same decision twice is one decision", async () => {
  const { id, taskId, msg } = await started();
  const body = { taskId, text: "Storage is postgres", quote: "Use postgres for storage", userMessageId: msg };
  const a = await record(id, body);
  const b = await record(id, body);
  expect(b).toMatchObject({ ok: true, result: { decisionId: (a as unknown as { result: { decisionId: string } }).result.decisionId } });
  expect(decisions()).toHaveLength(1);
});

test("a task holds twelve live decisions and the thirteenth is refused", async () => {
  const { id, taskId } = await started();
  const words = Array.from({ length: 13 }, (_, i) => `choose item${i}`);
  const msg = await say(words.join(". "));
  for (let i = 0; i < 12; i++) {
    const r = await record(id, { taskId, text: `Choose item${i}`, quote: words[i], userMessageId: msg });
    expect(r.ok).toBe(true);
  }
  const over = await record(id, { taskId, text: "Choose item12", quote: words[12], userMessageId: msg });
  expect(errorCode(over as never)).toBe("INVALID_ARGUMENT");
  expect(JSON.stringify(over)).toContain("Supersede one or ask the user which to drop.");
});

test("a new decision can replace one, undo brings the old one back, drop does not", async () => {
  const { id, taskId, msg } = await started();
  const first = (await record(id, { taskId, text: "Storage is postgres", quote: "Use postgres for storage", userMessageId: msg })) as unknown as { result: { decisionId: string } };
  const later = await say("Actually keep the old API. Keep the old API.");
  const second = (await record(id, {
    taskId, text: "Keep the old API", quote: "Keep the old API", userMessageId: later, supersedes: first.result.decisionId,
  })) as unknown as { result: { decisionId: string; replaced: string } };
  expect(second.result.replaced).toBe(first.result.decisionId);
  expect(decisions().find((d) => d.id === first.result.decisionId)).toMatchObject({
    state: "replaced", replacedBy: second.result.decisionId, endedBy: "lead",
  });
  expect(live().map((d) => d.id)).toEqual([second.result.decisionId]);

  await rig.svc.request({ kind: "undo_decision", decisionId: second.result.decisionId } as never, LOCAL);
  expect(decisions().find((d) => d.id === second.result.decisionId)).toMatchObject({ state: "undone", endedBy: "user" });
  expect(live().map((d) => d.id)).toEqual([first.result.decisionId]);
  await until_(() => rig.injected.some((l) => l.text.includes("took back") || l.text.includes("undid")), "the event");

  const third = (await record(id, {
    taskId, text: "Keep the old API", quote: "Keep the old API", userMessageId: later, supersedes: first.result.decisionId,
  })) as unknown as { result: { decisionId: string } };
  const forget = await say("Forget that, keep the old API is not needed.");
  const dropped = await rig.call(id, "drop_decision", { decisionId: third.result.decisionId, quote: "keep the old API", userMessageId: forget });
  expect(dropped.ok).toBe(true);
  expect(live()).toHaveLength(0);
  expect(decisions().find((d) => d.id === first.result.decisionId)!.state).toBe("replaced");
  expect(errorCode((await rig.call(id, "drop_decision", { decisionId: third.result.decisionId, quote: "Keep the old API", userMessageId: msg })) as never)).toBe("ALREADY_ANSWERED");
});

test("a decision is not dropped or replaced by the message it came from, or one older than it", async () => {
  const { id, taskId, msg } = await started();
  const first = (await record(id, { taskId, text: "Do not touch billing", quote: "Do not touch the billing code", userMessageId: msg })) as unknown as { result: { decisionId: string } };
  const own = await rig.call(id, "drop_decision", { decisionId: first.result.decisionId, quote: "Do not touch", userMessageId: msg });
  expect(errorCode(own as never)).toBe("MESSAGE_NOT_ASKING");
  const same = await record(id, { taskId, text: "Billing may change", quote: "billing code", userMessageId: msg, supersedes: first.result.decisionId });
  expect(errorCode(same as never)).toBe("MESSAGE_NOT_ASKING");
  const newer = await say("Also keep it small. Keep it small.");
  const second = (await record(id, { taskId, text: "Keep it small", quote: "Keep it small", userMessageId: newer })) as unknown as { result: { decisionId: string } };
  const older = await rig.call(id, "drop_decision", { decisionId: second.result.decisionId, quote: "Do not touch", userMessageId: msg });
  expect(errorCode(older as never)).toBe("MESSAGE_NOT_ASKING");
  expect(live().map((d) => d.id)).toEqual([first.result.decisionId, second.result.decisionId]);
});

async function until_(pred: () => boolean, what: string): Promise<void> {
  const { until } = await import("./support");
  await until(pred, what);
}

test("a replacement must be live and newer, may cross scopes, and an undo is the user's", async () => {
  const { id, taskId, msg } = await started();
  const task = (await record(id, { taskId, text: "Storage is postgres", quote: "Use postgres for storage", userMessageId: msg })) as unknown as { result: { decisionId: string } };
  expect(errorCode((await record(id, { taskId, text: "Keep the old API", quote: "Keep the old API", userMessageId: msg, supersedes: "nope" })) as never)).toBe("UNKNOWN_DECISION");
  const project = await record(id, {
    taskId: null, scope: "project", text: "Never touch billing", quote: "Do not touch the billing code",
    scopeQuote: "Do not touch the billing code", userMessageId: msg, supersedes: task.result.decisionId,
  });
  // The user's newer words are the safeguard: the same message cannot undo its own decision.
  expect(errorCode(project as never)).toBe("MESSAGE_NOT_ASKING");
  const later = await say("Actually never touch the billing code anywhere.");
  const across = await record(id, {
    taskId: null, scope: "project", text: "Never touch billing", quote: "never touch the billing code",
    scopeQuote: "never touch the billing code anywhere", userMessageId: later, supersedes: task.result.decisionId,
  });
  expect(across.ok).toBe(true);
  const res = (across as unknown as { result: { replaced: string; replacedScope: string; scope: string } }).result;
  expect(res).toMatchObject({ replaced: task.result.decisionId, replacedScope: expect.stringContaining("task "), scope: "project" });
  expect(rig.svc.state().decisions.find((x) => x.id === task.result.decisionId)!.state).toBe("replaced");
  const { undoDecision } = await import("../../src/lead/commands/decisions");
  await expect(undoDecision(ctxOf(rig), "lead", { decisionId: task.result.decisionId })).rejects.toMatchObject({ code: "NOT_THE_LEAD" });
  await expect(undoDecision(ctxOf(rig), "user", { decisionId: "nope" })).rejects.toMatchObject({ code: "UNKNOWN_DECISION" });
});

test("a decision for every task needs the user's words for that, and reaches later tasks", async () => {
  const { id, taskId, msg } = await started();
  const base = { text: "Never touch billing", quote: "Do not touch the billing code", userMessageId: msg };
  expect(errorCode((await record(id, { ...base, taskId: null, scope: "project" })) as never)).toBe("INVALID_ARGUMENT");
  expect(errorCode((await record(id, { ...base, taskId, scope: "project", scopeQuote: base.quote })) as never)).toBe("INVALID_ARGUMENT");
  expect(errorCode((await record(id, { ...base, taskId: null, scope: "project", scopeQuote: "never said" })) as never)).toBe("QUOTE_NOT_FOUND");
  const ok = await record(id, { ...base, taskId: null, scope: "project", scopeQuote: base.quote });
  expect(ok).toMatchObject({ ok: true, result: { scope: "project", taskId: null } });

  const later = await draftTask(rig, id, 2);
  expect(later.r.ok).toBe(true);
  expect(liveDecisionsFor(rig.svc.state(), later.taskId).map((d) => d.text)).toEqual(["Never touch billing"]);
  expect(liveDecisionsFor(rig.svc.state(), taskId)).toHaveLength(1);
});

test("the user moves a decision between one task and every task", async () => {
  const { id, taskId, msg } = await started();
  const made = (await record(id, { taskId, text: "Storage is postgres", quote: "Use postgres for storage", userMessageId: msg })) as unknown as { result: { decisionId: string } };
  const did = made.result.decisionId;
  await rig.svc.request({ kind: "set_decision_scope", decisionId: did, scope: "project" } as never, LOCAL);
  expect(decisions()[0]).toMatchObject({ scope: "project", taskId: null, scopeBy: "user" });
  expect(decisions()[0]!.scopeQuote).toBeUndefined();
  await expect(rig.svc.request({ kind: "set_decision_scope", decisionId: did, scope: "task" } as never, LOCAL)).rejects.toMatchObject({ code: "INVALID_ARGUMENT" });
  await rig.svc.request({ kind: "set_decision_scope", decisionId: did, scope: "task", taskId } as never, LOCAL);
  expect(decisions()[0]).toMatchObject({ scope: "task", taskId });
});

test("a decision made before its task exists is adopted by the task made from that message, and released when the draft goes", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const msg = await say("Please fix bug number 7 and use postgres for storage.");
  const r = await record(id, { taskId: null, text: "Storage is postgres", quote: "use postgres for storage", userMessageId: msg });
  expect(r).toMatchObject({ ok: true, result: { unused: true, taskId: null } });
  const made = await rig.call(id, "create_task", {
    title: "Fix bug 7", short: "Bug 7", areas: ["a"], userMessageIds: [msg],
    goals: [{ title: "Fix it", quote: "fix bug number 7", userMessageId: msg, proof: { kind: "report" }, expects: "the commit" }],
  });
  const taskId = String((made as unknown as { result: { taskId: string } }).result.taskId);
  expect(decisions()[0]!.taskId).toBe(taskId);
  await rig.svc.request({ kind: "discard_draft", taskId } as never, LOCAL);
  expect(decisions()[0]).toMatchObject({ state: "live", taskId: null });
});

test("a task takes a waiting decision it names, and a message moved to another task takes its decisions along", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const earlier = await say("Whatever we build next, use postgres for storage.");
  const r = await record(id, { taskId: null, text: "Storage is postgres", quote: "use postgres for storage", userMessageId: earlier });
  const did = (r as unknown as { result: { decisionId: string } }).result.decisionId;
  const first = await draftTask(rig, id, 1);
  expect(decisions()[0]!.taskId).toBeNull();

  const named = await say("please fix bug number 2");
  const made = await rig.call(id, "create_task", {
    title: "Fix bug 2", short: "Bug 2", areas: ["area-2"], userMessageIds: [named], decisionIds: [did],
    goals: [{ title: "Fix it", quote: "fix bug number 2", userMessageId: named, proof: { kind: "report" }, expects: "the commit" }],
  });
  const second = String((made as unknown as { result: { taskId: string } }).result.taskId);
  expect(decisions()[0]!.taskId).toBe(second);

  const said = await say("Keep the old API.");
  await rig.svc.request({ kind: "rebind_message", userMessageId: said, taskId: first.taskId } as never, LOCAL);
  const kept = await record(id, { taskId: first.taskId, text: "Keep the old API", quote: "Keep the old API", userMessageId: said });
  const keptId = (kept as unknown as { result: { decisionId: string } }).result.decisionId;
  await rig.svc.request({ kind: "rebind_message", userMessageId: said, taskId: second } as never, LOCAL);
  expect(decisions().find((x) => x.id === keptId)).toMatchObject({ state: "live", taskId: second });
});

test("an update cut to fit is sent once, and the agent is up to date afterwards", async () => {
  const { taskId, workerId, msg } = await started();
  await ctxOf(rig).mutate((d) => {
    for (let i = 0; i < 5; i++) {
      d.decisions.push({
        id: `d${i}`, text: `Keep part ${i}`, quote: `keep part ${i}`, sourceMessageId: msg,
        scope: "task", taskId, scopeBy: "lead", state: "live", at: i + 1,
      });
    }
  });
  // A message with room for three of the five, as a long list would be cut.
  const cut: typeof renderWorkerDecisionsUpdate = (list, ended) => ({ text: renderWorkerDecisionsUpdate(list.slice(0, 3), ended).text, omitted: list.length - 3 });
  const updates = () => rig.injected.filter((l) => l.sessionId === workerId && l.text.includes("The decisions for this task, in the user"));
  await syncWorkerDecisions(ctxOf(rig), [workerId], cut);
  await until_(() => updates().length === 1, "the update");
  expect(workersToSync(rig.svc.state(), "all")).toEqual([]);
  expect(rig.svc.state().workers[0]!.decisionIdsSeen).toHaveLength(3);
  await syncWorkerDecisions(ctxOf(rig), [workerId], cut);
  await new Promise((r) => setTimeout(r, 30));
  expect(updates()).toHaveLength(1);
});

test("a decision named as ended is not named again in the next update", async () => {
  const { taskId, workerId, msg } = await started();
  const push = (id: string, at: number) =>
    ctxOf(rig).mutate((d) => {
      d.decisions.push({
        id, text: `Keep part ${id}`, quote: `keep part ${id}`, sourceMessageId: msg,
        scope: "task", taskId, scopeBy: "lead", state: "live", at,
      });
    });
  const updates = () => rig.injected.filter((l) => l.sessionId === workerId && l.text.includes("The decisions for this task, in the user"));
  await push("a", 1);
  await syncWorkerDecisions(ctxOf(rig), [workerId]);
  await until_(() => updates().length === 1, "the first update");

  await ctxOf(rig).mutate((d) => { d.decisions.find((x) => x.id === "a")!.state = "dropped"; });
  await syncWorkerDecisions(ctxOf(rig), [workerId]);
  await until_(() => updates().length === 2, "the update that ends it");
  expect(updates()[1]!.text).toContain("No longer in force");

  await push("b", 2);
  await syncWorkerDecisions(ctxOf(rig), [workerId]);
  await until_(() => updates().length === 3, "the next update");
  expect(updates()[2]!.text).toContain("keep part b");
  expect(updates()[2]!.text).not.toContain("No longer in force");
});

function extraDecision(taskId: string, msg: string, n: number) {
  return {
    id: `extra-${n}`, text: `Extra ${n}`, quote: "Keep the old API", sourceMessageId: msg, scope: "task" as const, taskId,
    scopeBy: "lead" as const, state: "live" as const, at: Date.now() + n,
  };
}

test("an older update that finishes after a newer one does not overwrite what the agent was last told", async () => {
  const { taskId, workerId, msg } = await started();
  const ctx = ctxOf(rig);
  const original = ctx.mutate;
  await original((d) => {
    d.decisions.push(extraDecision(taskId, msg, 1));
  });
  let newer: Promise<void> | undefined;
  ctx.mutate = (async (fn: never, opts: never) => {
    if (newer === undefined && String(fn).includes("decisionIdsSent")) {
      await original((d) => {
        d.decisions.push(extraDecision(taskId, msg, 2));
      });
      newer = syncWorkerDecisions(ctx, [workerId]);
      await Promise.race([newer, new Promise((r) => setTimeout(r, 300))]);
    }
    return original(fn, opts);
  }) as typeof ctx.mutate;
  await syncWorkerDecisions(ctx, [workerId]);
  expect(newer).toBeDefined();
  await newer;
  ctx.mutate = original;
  expect([...rig.svc.state().workers[0]!.decisionIdsSent!].sort()).toEqual(["extra-1", "extra-2"]);
});

test("a decision dropped while its update was on the way is named as ended in the next one", async () => {
  const { taskId, workerId, msg } = await started();
  const ctx = ctxOf(rig);
  const original = ctx.mutate;
  const updates = () => rig.injected.filter((l) => l.sessionId === workerId && l.text.includes("The decisions for this task, in the user"));
  await original((d) => {
    d.decisions.push(extraDecision(taskId, msg, 1));
  });
  let dropped = false;
  ctx.mutate = (async (fn: never, opts: never) => {
    if (!dropped && String(fn).includes("decisionIdsSent")) {
      dropped = true;
      await original((d) => {
        d.decisions.find((x) => x.id === "extra-1")!.state = "dropped";
      });
    }
    return original(fn, opts);
  }) as typeof ctx.mutate;
  await syncWorkerDecisions(ctx, [workerId]);
  ctx.mutate = original;
  expect(dropped).toBe(true);
  await until_(() => updates().length === 1, "the update that named it");
  await syncWorkerDecisions(ctx, [workerId]);
  await until_(() => updates().length === 2, "the update that ends it");
  expect(updates()[1]!.text).toContain("No longer in force: \"Keep the old API\"");
});

test("a task-scoped decision may replace a project rule, and undoing it tells the agents of every task the rule is back", async () => {
  const { id, taskId, workerId, msg } = await started();
  const other = await draftTask(rig, id, 2);
  const project = (await record(id, {
    taskId: null, scope: "project", text: "Never touch billing", quote: "Do not touch the billing code", scopeQuote: "Do not touch the billing code", userMessageId: msg,
  })) as unknown as { result: { decisionId: string } };
  const updates = () => rig.injected.filter((l) => l.sessionId === workerId && l.text.includes("The decisions for this task, in the user"));
  await until_(() => updates().length === 1, "the first update");

  const later = await say("For the second bug only, billing may change.");
  const narrower = (await record(id, {
    taskId: other.taskId, text: "Billing may change here", quote: "billing may change", userMessageId: later, supersedes: project.result.decisionId,
  })) as unknown as { ok: boolean; result: { decisionId: string; replacedScope: string } };
  expect(narrower.ok).toBe(true);
  expect(rig.svc.state().decisions.find((x) => x.id === project.result.decisionId)!.state).toBe("replaced");
  await until_(() => updates().length === 2, "the update that ends the project rule");
  expect(liveDecisionsFor(rig.svc.state(), taskId)).toHaveLength(0);

  const { undoDecision } = await import("../../src/lead/commands/decisions");
  await undoDecision(ctxOf(rig), "user", { decisionId: narrower.result.decisionId });
  expect(liveDecisionsFor(rig.svc.state(), taskId).map((d) => d.id)).toEqual([project.result.decisionId]);
  await until_(() => updates().length === 3, "the update that brings the project rule back");
  expect(updates()[2]!.text).toContain("Do not touch the billing code");
});

/** Drafts one task per number, each resting on the same message, and says which were refused. */
async function tasksCiting(leadId: string, msg: string, quote: string, numbers: readonly number[]): Promise<(string | undefined)[]> {
  const out: (string | undefined)[] = [];
  for (const n of numbers) {
    const r = await rig.call(leadId, "create_task", {
      title: `Work ${n}`, short: `W${n}`, areas: [`area-${n}`], userMessageIds: [msg],
      goals: [{ title: "Open it", quote, userMessageId: msg, proof: { kind: "report" }, expects: "the pull request link" }],
    });
    out.push(errorCode(r as never));
  }
  return out;
}

test("after Start fresh a new Lead conversation finds the message behind a rule for every task and cites it", async () => {
  rig = makeRig();
  const first = await openLeadRow(rig);
  const msg = await say("In this project always open a pull request when work is done.");
  await record(first, {
    taskId: null, scope: "project", text: "Open a pull request when work is done", quote: "always open a pull request",
    scopeQuote: "In this project always", userMessageId: msg,
  });
  const fresh = await rig.svc.request({ kind: "start_fresh" } as never, LOCAL);
  const id = String(fresh.sessionId ?? rig.svc.state().lead!.sessionId);
  expect(id).not.toBe(first);
  rig.svc.mintToolSecret(id, "run2");
  const overview = (await rig.call(id, "get_state")) as unknown as { result: { projectDecisions: { userMessageId: string }[] } };
  expect(overview.result.projectDecisions.map((d) => d.userMessageId)).toEqual([msg]);
  expect(await tasksCiting(id, overview.result.projectDecisions[0]!.userMessageId, "always open a pull request", [1])).toEqual([undefined]);
});

test("one message backs any number of tasks", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const once = await say("Open a pull request for each of these.");
  expect(await tasksCiting(id, once, "Open a pull request", [1, 2, 3, 4, 5, 6, 7, 8])).toEqual(Array(8).fill(undefined));
  expect(rig.svc.state().userMessages.find((m) => m.id === once)!.alsoTaskIds).toHaveLength(7);
});

test("a decision takes a message the Lead put on another task and goes with it, but not one the user put there", async () => {
  rig = makeRig();
  const id = await openLeadRow(rig);
  const { taskId: first } = await draftTask(rig, id, 1);
  const { taskId: second } = await draftTask(rig, id, 2);
  const shared = await say("Keep the old API.");
  await rig.call(id, "triage_message", { userMessageId: shared, outcome: "follow_up", taskIds: [first] });
  const body = { taskId: second, text: "Keep the old API", quote: "Keep the old API" };
  expect((await record(id, { ...body, userMessageId: shared })).ok).toBe(true);
  expect(rig.svc.state().userMessages.find((m) => m.id === shared)).toMatchObject({ taskId: first });
  expect(live().map((d) => d.taskId)).toEqual([second]);
  await rig.svc.request({ kind: "rebind_message", userMessageId: shared, taskId: first } as never, LOCAL);
  expect(live().map((d) => d.taskId)).toEqual([first]);

  const refused = await record(id, { ...body, userMessageId: shared });
  expect(errorCode(refused as never)).toBe("MESSAGE_NOT_BOUND");
  expect(JSON.stringify(refused)).toContain("The user put this message on task");
});
