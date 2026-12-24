import { afterEach, describe, expect, test } from "bun:test";
import { randomUUID } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname } from "node:path";
import {
  GET_STATE_FINISHED_CHARS,
  GET_STATE_OLD_MESSAGE_CHARS,
  GET_STATE_RESULT_CHARS,
  defaultLeadGit,
  type LeadGit,
  type LeadStoreState,
  type LeadTask,
} from "../../src/lead/contracts";
import { doneLogPath } from "../../src/lead/done-log";
import type { LeadCtx } from "../../src/lead/service";
import { draftTask, makeRig, openLeadRow, type Rig } from "./support";

let rig: Rig;
afterEach(() => rig?.cleanup());

const gitCalls: string[][] = [];
let dirtyLines = 0;
let statusExit = 0;

const spy: LeadGit = async (cwd, args) => {
  gitCalls.push(args as string[]);
  if (statusExit !== 0 && args[0] === "status") return { exitCode: statusExit, stdout: "", stderr: "" } as never;
  if (dirtyLines > 0 && args[0] === "status") {
    return { exitCode: 0, stdout: Array.from({ length: dirtyLines }, (_, i) => ` M src/some/rather/long/folder/name/file-${i}.ts`).join("\n"), stderr: "" } as never;
  }
  return defaultLeadGit(cwd, args);
};

const ctxOf = () => (rig.svc as unknown as { ctx: LeadCtx }).ctx;
const mutate = (fn: (d: LeadStoreState) => void) => ctxOf().mutate(fn);

async function boot() {
  dirtyLines = 0;
  statusExit = 0;
  rig = makeRig({ git: spy });
  const id = await openLeadRow(rig);
  const { taskId } = await draftTask(rig, id);
  const template = structuredClone(rig.svc.state().tasks.find((t) => t.id === taskId)!);
  await mutate((d) => void (d.tasks = []));
  return { id, template };
}

function task(template: LeadTask, n: number, over: Partial<LeadTask> = {}): LeadTask {
  const t = structuredClone(template);
  return Object.assign(t, {
    id: randomUUID(),
    title: `Task ${n}`,
    order: n,
    state: "working",
    goals: t.goals.map((g) => ({ ...g, id: randomUUID() })),
    ...over,
  });
}

const finishedTask = (template: LeadTask, n: number, over: Partial<LeadTask> = {}) => {
  const t = task(template, n, { state: "done", finishedAt: 1_000_000 + n, ...over });
  t.goals = t.goals.map((g) => ({ ...g, state: "done" }));
  return t;
};

const worker = (taskId: string, n: number) => ({
  sessionId: randomUUID(),
  taskId,
  tool: "claude-code",
  name: "w",
  branch: `orchestrator/t${n}/x`,
  checkoutKind: "managed-worktree" as const,
  startedAt: 1,
  wantRunning: false,
  lastReportAt: 7,
  profile: { checkoutPath: rig.repo },
});

type State = Record<string, any>;

async function read(id: string, args: unknown = {}): Promise<{ result: State; size: number }> {
  const r = await rig.call(id, "get_state", args);
  if (!r.ok) throw new Error(r.error.message);
  return { result: r.result as State, size: JSON.stringify(r).length };
}

describe("finished tasks", () => {
  test("100 are all listed by full id, and none costs a git call", async () => {
    const { id, template } = await boot();
    const all = Array.from({ length: 100 }, (_, n) => finishedTask(template, n));
    await mutate((d) => {
      d.tasks = all;
      d.workers = all.map((t, n) => worker(t.id, n));
    });
    gitCalls.length = 0;
    const { result, size } = await read(id);
    expect(gitCalls).toHaveLength(0);
    expect(size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    expect(result.tasks).toEqual([]);
    expect(JSON.stringify(result.finishedTasks).length).toBeLessThanOrEqual(GET_STATE_FINISHED_CHARS);
    const listed = result.finishedTasks.map((t: State) => t.id);
    // Newest finished first.
    expect(listed).toEqual(all.map((t) => t.id).reverse());
    expect(result.finishedTasks[0].branch).toBe("orchestrator/t99/x");
  });
  test("100 without a branch are all listed, with nothing omitted", async () => {
    const { id, template } = await boot();
    await mutate((d) => void (d.tasks = Array.from({ length: 100 }, (_, n) => finishedTask(template, n))));
    const { result } = await read(id);
    expect(result.finishedTasks).toHaveLength(100);
    expect(result.omitted).toBeUndefined();
  });
  test("past the cap the counts are exact and tasks with something open are kept", async () => {
    const { id, template } = await boot();
    const all = Array.from({ length: 300 }, (_, n) => finishedTask(template, n, { title: `A finished task with quite a long title ${n}` }));
    // The oldest three still have something open.
    all[0]!.goals[0]!.state = "open" as never;
    await mutate((d) => {
      d.tasks = all;
      d.approvals = [{ id: randomUUID(), taskId: all[1]!.id, kind: "worker_prompt", command: "git push", hard: false, createdAt: 1, state: "open" }];
      d.needsYou = [{ id: randomUUID(), taskId: all[2]!.id, kind: "no_proof", since: 1 }];
    });
    const { result, size } = await read(id);
    expect(size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    expect(Object.keys(result)[0]).toBe("omitted");
    const listed: State[] = result.finishedTasks;
    const byId = new Map(listed.map((t) => [t.id, t]));
    expect(byId.get(all[0]!.id)!.unfinishedGoals).toHaveLength(1);
    expect(byId.get(all[1]!.id)!.openApprovals[0].command).toBe("git push");
    expect(byId.get(all[2]!.id)!.openCards[0].kind).toBe("no_proof");
    expect(result.omitted.join(" ")).toContain(`${300 - listed.length} of 300 finished tasks are not in finishedTasks.`);
    const shown = new Set(listed.map((t) => t.id));
    expect(result.moreFinishedTaskIds).toEqual(all.map((t) => t.id).reverse().filter((x) => !shown.has(x)));
  });
  test("100 with a branch and a pull request can all be read, by entry or by id", async () => {
    const { id, template } = await boot();
    const all = Array.from({ length: 100 }, (_, n) =>
      finishedTask(template, n, { pr: { url: `https://github.com/some-owner/some-repository/pull/${1000 + n}`, at: 1, goalId: template.goals[0]!.id } }),
    );
    await mutate((d) => {
      d.tasks = all;
      d.workers = all.map((t, n) => worker(t.id, n));
    });
    const { result } = await read(id);
    expect(result.moreFinishedTaskIds.length).toBeGreaterThan(0);
    expect([...result.finishedTasks.map((t: State) => t.id), ...result.moreFinishedTaskIds]).toEqual(all.map((t) => t.id).reverse());
    const more = await read(id, { taskIds: result.moreFinishedTaskIds.slice(0, 1) });
    expect(more.result.tasks[0].pr.url).toContain("/pull/");
  });
  test("a task reopened after it was done is unfinished", async () => {
    const { id, template } = await boot();
    const t = task(template, 1, { state: "queued", finishedAt: 5 });
    await mutate((d) => void (d.tasks = [t]));
    const { result } = await read(id);
    expect(result.tasks.map((x: State) => x.id)).toEqual([t.id]);
    expect(result.finishedTasks).toEqual([]);
  });
});

async function worstCase(template: LeadTask) {
  const long = (n: number) => "word ".repeat(Math.ceil(n / 5)).slice(0, n);
  const open = Array.from({ length: 150 }, (_, n) => {
    const t = task(template, n, { title: long(60) });
    t.goals = Array.from({ length: 30 }, (_, g) => ({ ...t.goals[0]!, id: randomUUID(), state: g % 2 ? "done" : "open", expects: long(300) })) as never;
    return t;
  });
  const done = Array.from({ length: 100 }, (_, n) => finishedTask(template, 200 + n, { title: long(60) }));
  const items = Array.from({ length: 49 }, (_, n) =>
    task(template, 400 + n, { state: "draft", title: long(60), todos: { source: "agent", handPlaced: false, changes: [] } as never }),
  );
  await mutate((d) => {
    d.tasks = [...open, ...done, ...items];
    d.workers = open.slice(0, 100).map((t, n) => worker(t.id, n));
    d.userMessages = Array.from({ length: 60 }, (_, n) => ({
      id: randomUUID(), at: n, text: long(8_000), via: "chat" as const, taskId: null, binding: null,
    }));
    d.decisions = Array.from({ length: 36 }, (_, n) => ({
      id: randomUUID(), text: long(200), quote: long(500), why: { quote: long(500), sourceMessageId: "m" }, sourceMessageId: "m",
      scope: (["project", "lead", "task"] as const)[n % 3]!, taskId: null, scopeBy: "lead" as const, state: "live" as const, at: n,
    }));
  });
  for (const w of rig.svc.state().workers) ctxOf().reports.set(w.sessionId, [long(5_500)]);
  dirtyLines = 60;
  return { open };
}

describe("size", () => {
  test("the overview of a huge project stays under the cap and names every unfinished task", async () => {
    const { id, template } = await boot();
    const { open } = await worstCase(template);
    const { result, size } = await read(id);
    expect(size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    expect(result.omitted.length).toBeGreaterThan(0);
    expect(result.tasks.map((t: State) => t.id)).toEqual(open.map((t) => t.id));
    for (const m of result.untriagedMessages) expect(m.text).toContain("[cut: ");
  }, 60_000);
  test("an unfinished task that is cut keeps what is open on it, and a failed git status is not a count", async () => {
    const { id, template } = await boot();
    const tasks = Array.from({ length: 12 }, (_, n) => {
      const t = task(template, n);
      t.goals = Array.from({ length: 20 }, () => ({ ...t.goals[0]!, id: randomUUID(), expects: "word ".repeat(30) })) as never;
      return t;
    });
    const last = tasks.at(-1)!;
    const agent = worker(last.id, 11);
    const approval = randomUUID();
    await mutate((d) => {
      d.tasks = tasks;
      d.workers = [...tasks.slice(0, -1).map((t, n) => worker(t.id, n)), agent];
      d.approvals = [{ id: approval, taskId: last.id, kind: "worker_prompt", command: "git push", hard: false, createdAt: 1, state: "open" }];
      d.needsYou = [
        { id: "card-no-proof", taskId: last.id, kind: "no_proof", since: 1 },
        { id: "card-question", taskId: last.id, kind: "worker_question", workerId: agent.sessionId, waitsOn: "lead", since: 1 },
      ];
    });
    statusExit = 128;
    const { result, size } = await read(id);
    expect(size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    const cut = result.tasks.at(-1);
    expect(cut.id).toBe(last.id);
    expect(cut.workers).toBeUndefined();
    expect(cut.openCards).toEqual([{ needsYouId: "card-no-proof", kind: "no_proof" }]);
    expect(cut.openApprovals).toEqual([{ id: approval, command: "git push" }]);
    expect(cut.agentQuestions).toEqual([{ needsYouId: "card-question", workerId: agent.sessionId, waitsOn: "lead" }]);
    expect(result.tasks[0].workers[0].dirtyFiles).toEqual(["?"]);
    expect(result.tasks[0].workers[0].dirtyFileCount).toBeUndefined();
  });
  test("taskIds keeps whole tasks in order and names the rest", async () => {
    const { id, template } = await boot();
    const { open } = await worstCase(template);
    const asked = open.slice(0, 10).map((t) => t.id);
    const { result, size } = await read(id, { taskIds: asked });
    expect(size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    const got = result.tasks.map((t: State) => t.id);
    expect(got).toEqual(asked.slice(0, got.length));
    expect(got.length).toBeLessThan(10);
    expect(result.omitted.join(" ")).toContain(`taskIds ${asked.slice(got.length).join(", ")}.`);
  }, 60_000);
  test("one task too large on its own has its reports visibly cut", async () => {
    const { id, template } = await boot();
    const t = task(template, 1);
    await mutate((d) => {
      d.tasks = [t];
      d.workers = Array.from({ length: 8 }, (_, n) => worker(t.id, n));
    });
    for (const w of rig.svc.state().workers) ctxOf().reports.set(w.sessionId, [`START ${"x".repeat(5_400)} END`]);
    const { result, size } = await read(id, { taskIds: [t.id] });
    expect(size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    const report = result.tasks[0].workers[0].lastReport.text as string;
    expect(report).toContain("characters of this report left out here; read_agent_history");
    expect(report.startsWith("START")).toBe(true);
    expect(report.endsWith("END")).toBe(true);
  });
  test("search over a huge project stays under the cap and counts what it left out", async () => {
    const { id, template } = await boot();
    await worstCase(template);
    const { result, size } = await read(id, { search: "word" });
    expect(size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    expect(result.searched).toBe(299);
    expect(result.omitted.join(" ")).toContain(`${299 - result.matches.length} more matching tasks are not shown`);
  }, 60_000);
});

describe("modes", () => {
  test("report text comes only with taskIds, also for a finished task", async () => {
    const { id, template } = await boot();
    const t = task(template, 1);
    const f = finishedTask(template, 2);
    await mutate((d) => {
      d.tasks = [t, f];
      d.workers = [worker(t.id, 1), worker(f.id, 2)];
    });
    for (const w of rig.svc.state().workers) ctxOf().reports.set(w.sessionId, ["THE-REPORT-TEXT"]);
    const over = await read(id);
    expect(over.result.tasks[0].workers[0].lastReport).toEqual({ at: 7 });
    expect(JSON.stringify(over.result)).not.toContain("THE-REPORT-TEXT");
    const full = await read(id, { taskIds: [f.id, "nope"] });
    expect(full.result.tasks[0].workers[0].lastReport.text).toBe("THE-REPORT-TEXT");
    expect(full.result.tasks[0].goals).toHaveLength(1);
    expect(full.result.notFound).toEqual(["nope"]);
  });
  test("search reaches closed tasks, the done record and decision texts, and says when nothing matched", async () => {
    const { id, template } = await boot();
    const closed = finishedTask(template, 1, { title: "Parser Fix", closedAt: 9 });
    const other = task(template, 2, { title: "Unrelated" });
    await mutate((d) => {
      d.tasks = [closed, other];
      d.decisions = [{
        id: randomUUID(), text: "Use the tokenizer", quote: "tokenizer", sourceMessageId: "m", scope: "task", taskId: other.id,
        scopeBy: "lead", state: "live", at: 1,
      }];
    });
    const gone = randomUUID();
    writeDoneRows([doneRow({ id: gone, title: "Old parser work" })]);
    const hit = (await read(id, { search: "PARSER" })).result;
    expect(hit.matches.map((m: State) => m.id)).toEqual([closed.id, gone]);
    expect(hit.matches[0]).toMatchObject({ title: "Parser Fix", state: "done", closed: true });
    expect((await read(id, { search: "tokenizer unrelated" })).result.matches.map((m: State) => m.id)).toEqual([other.id]);
    const none = (await read(id, { search: "parser tokenizer" })).result;
    expect(none.matches).toEqual([]);
    expect(none.note).toContain("No task matched");
  });
  test("two arguments and only unknown ids are refused", async () => {
    const { id } = await boot();
    for (const args of [{ taskIds: ["a"], search: "b" }, { taskIds: ["a"], messageIds: ["b"] }, { messageIds: ["a"], search: "b" }]) {
      const both = await rig.call(id, "get_state", args);
      expect(both.ok ? "" : both.error.message).toBe("Pass only one of taskIds, messageIds or search.");
    }
    const unknown = await rig.call(id, "get_state", { taskIds: ["nope"] });
    expect(unknown.ok ? "" : unknown.error.code).toBe("UNKNOWN_TASK");
  });
});

test("a done goal keeps what proved it readable by id once its agent and report are gone", async () => {
  const { id, template } = await boot();
  const t = finishedTask(template, 1);
  const open = task(template, 2);
  for (const x of [t, open]) x.goals = x.goals.map((g) => ({ ...g, state: "done", proofLine: "212 pass", citation: "The refresh call was never sent." }));
  await mutate((d) => void (d.tasks = [t, open]));
  const goal = (await read(id, { taskIds: [t.id] })).result.tasks[0].goals[0];
  expect(goal).toMatchObject({ proofLine: "212 pass", provedBy: "The refresh call was never sent." });
  expect(JSON.stringify((await read(id)).result)).not.toContain("refresh call");
});

const writeDoneRows = (rows: object[]) => {
  const path = doneLogPath(rig.abDir, "p");
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, rows.map((r) => `${JSON.stringify(r)}\n`).join(""));
};

const doneRow = (over: object) => ({ id: randomUUID(), title: "Old work", state: "done", finishedAt: 1, closedAt: 2, n: 1, m: 1, branches: [], mergedInto: [], ...over });

const WORK = {
  summary: "Rewrote the zebra cache",
  branches: ["orchestrator/t1/cache"],
  mergedInto: ["release/next"],
  pr: "https://github.com/o/r/pull/41",
};

describe("search of old tasks", () => {
  test("closed tasks are found by summary, branch, merge target and pull request, and say where the work is", async () => {
    const { id, template } = await boot();
    const closed = finishedTask(template, 1, {
      title: "Cache",
      closedAt: 9,
      doneSummary: WORK.summary,
      branchesLeft: WORK.branches,
      pr: { url: WORK.pr, at: 1, goalId: template.goals[0]!.id },
    });
    closed.goals = closed.goals.map((g) => ({ ...g, state: "done", proof: { kind: "merge", into: WORK.mergedInto[0]! } }) as never);
    const gone = doneRow({ title: "Older cache", ...WORK });
    await mutate((d) => void (d.tasks = [closed]));
    writeDoneRows([gone, doneRow({ id: closed.id, title: "Cache", closedAt: 9, ...WORK })]);
    for (const word of ["zebra", "t1/cache", "release/next", "pull/41"]) {
      const matches = (await read(id, { search: word })).result.matches as State[];
      expect(matches.map((m) => m.id).sort()).toEqual([closed.id, gone.id].sort());
      for (const m of matches) expect(m).toMatchObject(WORK);
    }
    const result = (await read(id, { search: "zebra" })).result;
    expect(result.omitted.join(" ")).toContain("what the match holds is all that is kept");
    expect(result.matches.find((m: State) => m.id === closed.id).noBranch).toBeUndefined();
  });

  test("a stored closed task that does not name its branches is found by those in its done record", async () => {
    const { id, template } = await boot();
    const closed = finishedTask(template, 1, { title: "Cache", closedAt: 9 });
    await mutate((d) => void (d.tasks = [closed]));
    writeDoneRows([doneRow({ id: closed.id, title: "Cache", closedAt: 9, branches: ["orchestrator/t7/x"] })]);
    const { matches } = (await read(id, { search: "orchestrator/t7" })).result;
    expect(matches).toMatchObject([{ id: closed.id, branches: ["orchestrator/t7/x"] }]);
  });

  test("an unclosed task is found by its agent's branch and keeps the short shape", async () => {
    const { id, template } = await boot();
    const t = task(template, 1, { title: "Live", newBranch: { name: "feature/giraffe", at: 1 } });
    await mutate((d) => {
      d.tasks = [t];
      d.workers = [worker(t.id, 7)];
    });
    for (const word of ["orchestrator/t7", "giraffe"]) {
      const matches = (await read(id, { search: word })).result.matches as State[];
      expect(matches).toEqual([{ id: t.id, title: "Live", state: "working", closed: false }]);
    }
  });
});

const message = (over: object = {}) => ({
  id: randomUUID(), at: 1, text: "hello", via: "chat" as const, taskId: null, binding: null, ...over,
});
const dealt = { triage: { outcome: "discussion" as const, taskIds: [], at: 2 } };

describe("chat text", () => {
  test("a message is listed once, and a long dealt-with one is cut and read whole by id", async () => {
    const { id } = await boot();
    const long = "a".repeat(2_000);
    const open = message({ text: `open ${long}` });
    const old = message({ text: long, ...dealt });
    await mutate((d) => void (d.userMessages = [old, open] as never));
    const { result } = await read(id);
    expect(result.untriagedMessages.map((m: State) => m.id)).toEqual([open.id]);
    expect(result.untriagedMessages[0].text).toBe(open.text);
    expect(result.unboundMessages.map((m: State) => m.id)).toEqual([old.id]);
    expect(result.unboundMessages[0].text).toBe(
      `${long.slice(0, GET_STATE_OLD_MESSAGE_CHARS)} [cut: ${long.length - GET_STATE_OLD_MESSAGE_CHARS} more characters of this message are not shown]`,
    );
    expect(result.omitted.join(" ")).toContain("get_state with messageIds reads them in full. Never quote across a cut mark.");
    const whole = (await read(id, { messageIds: [old.id] })).result;
    expect(whole.messages).toEqual([{ id: old.id, at: 1, taskId: null, text: long }]);
    expect(whole.omitted).toBeUndefined();
  });

  test("a size step does not lengthen a dealt-with message again, and older counts stay apart", async () => {
    const { id } = await boot();
    await mutate((d) => {
      d.userMessages = [
        ...Array.from({ length: 40 }, (_, n) => message({ at: n, text: "b".repeat(8_000), ...dealt })),
        ...Array.from({ length: 33 }, (_, n) => message({ at: 100 + n, text: "c".repeat(3_000) })),
      ] as never;
    });
    const { result, size } = await read(id);
    expect(size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    for (const m of result.unboundMessages) expect(m.text.length).toBeLessThan(GET_STATE_OLD_MESSAGE_CHARS + 100);
    const notes = result.omitted.join(" ");
    expect(notes).toContain(`${33 - result.untriagedMessages.length} older messages you have not dealt with`);
    expect(notes).toContain(`${40 - result.unboundMessages.length} older messages that belong to no task`);
  });

  test("the notes count toward the cap when the rest only just fits", async () => {
    const { id } = await boot();
    const old = Array.from({ length: 35 }, (_, n) => message({ at: n, text: "a".repeat(400), ...dealt }));
    const fill = async (last: number) => {
      const open = [15_000, 6_000, last].map((n, i) => message({ at: 100 + i, text: "b".repeat(n) }));
      await mutate((d) => void (d.userMessages = [...old, ...open] as never));
      return read(id);
    };
    const { result } = await fill(100);
    const { omitted: _, ...body } = result;
    // A body 50 characters under the cap, which leaves no room for any note.
    const { size } = await fill(100 + GET_STATE_RESULT_CHARS - 50 - JSON.stringify({ ok: true, result: body }).length);
    expect(size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
  });

  test("messageIds keeps the asked order, names unknown ids and marks a kept opening", async () => {
    const { id, template } = await boot();
    const t = task(template, 1);
    const other = randomUUID();
    const a = message({ taskId: t.id, binding: "lead", alsoTaskIds: [other] });
    const b = message({ text: "only the opening", trimmed: true });
    await mutate((d) => {
      d.tasks = [t];
      d.userMessages = [a, b] as never;
    });
    const { result } = await read(id, { messageIds: [b.id, "nope", a.id, b.id] });
    expect(result.messages).toEqual([
      { id: b.id, at: 1, taskId: null, text: "only the opening", trimmed: true },
      { id: a.id, at: 1, taskId: t.id, text: "hello", alsoTaskIds: [other] },
    ]);
    expect(result.notFound).toEqual(["nope"]);
    expect(result.omitted.join(" ")).toContain(`kept only the opening of these messages: ${b.id}.`);
    const unknown = await rig.call(id, "get_state", { messageIds: ["nope"] });
    expect(unknown.ok ? "" : unknown.error.code).toBe("UNKNOWN_MESSAGE");
  });

  test("messageIds past the cap names the rest, and one too large alone is cut", async () => {
    const { id } = await boot();
    const all = Array.from({ length: 10 }, () => message({ text: "d".repeat(8_000) }));
    const escaped = message({ text: "\u0001".repeat(8_000) });
    await mutate((d) => void (d.userMessages = [...all, escaped] as never));
    const asked = all.map((m) => m.id);
    const { result, size } = await read(id, { messageIds: asked });
    expect(size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    const got = result.messages.map((m: State) => m.id);
    expect(got).toEqual(asked.slice(0, got.length));
    expect(got.length).toBeLessThan(10);
    expect(result.omitted.join(" ")).toContain(`messageIds ${asked.slice(got.length).join(", ")}.`);
    const big = await read(id, { messageIds: [escaped.id] });
    expect(big.size).toBeLessThanOrEqual(GET_STATE_RESULT_CHARS);
    expect(big.result.messages[0].text).toContain("[cut: ");
  });
});
