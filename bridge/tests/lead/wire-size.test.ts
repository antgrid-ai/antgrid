import { expect, test } from "bun:test";
import { AREA_MAX, CHANGED_BECAUSE_MAX, GOAL_REF_MAX, LEAD_STATE_MAX_BYTES, MAX_GOALS_PER_TASK, NOW_TEXT_MAX, QUESTION_DESCRIPTION_MAX, QUESTION_LABEL_MAX, QUESTION_OPTION_ID_MAX, QUESTION_OPTIONS_MAX, QUESTION_PROMPT_MAX, TASK_WIRE_TARGET_BYTES, SHORT_TITLE_MAX, TITLE_MAX } from "../../src/lead/contracts";
import { buildLeadStateWire } from "../../src/lead/wire";
import { failedHandOver, goal, message, needsYou, store, task } from "./wire-fixtures";

const GOALS_AT_CAP = MAX_GOALS_PER_TASK;

test("twenty tasks at the stored goal cap serialize to 64 KB or less", () => {
  const tasks = [];
  const messages = [];
  const items = [];
  for (let i = 0; i < 20; i++) {
    const id = `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`;
    const mid = `11111111-1111-4111-8111-${String(i).padStart(12, "0")}`;
    messages.push(message({ id: mid, taskId: id, text: "word ".repeat(80).trim() }));
    const ne = needsYou({ taskId: id });
    items.push(ne);
    tasks.push(task({
      id, order: i, firstMessageId: mid, title: "T".repeat(TITLE_MAX), short: "S".repeat(SHORT_TITLE_MAX),
      areas: Array.from({ length: 4 }, () => "a".repeat(AREA_MAX)),
      goals: Array.from({ length: GOALS_AT_CAP }, (_, g) => goal({
        id: `22222222-2222-4222-8222-${String(i * 100 + g).padStart(12, "0")}`,
        title: "G".repeat(TITLE_MAX), ref: "R".repeat(GOAL_REF_MAX),
        state: g % 2 ? "done" : "active",
        quote: "Q".repeat(500), citation: "C".repeat(2000), expects: "E".repeat(300), assumed: "A".repeat(120), changedBecause: "B".repeat(CHANGED_BECAUSE_MAX),
        stop: { kind: "user", setAt: 1_700_000_000_000, sourceMessageId: mid },
        needsEvidence: true,
        evidence: Array.from({ length: 5 }, (_, e) => ({ id: `abcdef0${e}`, name: "n".repeat(200), cited: "c".repeat(1000), bytes: 1, mediaType: "m".repeat(100), at: 1 })),
      })),
      noBranch: true,
      handOver: failedHandOver({ name: "N".repeat(60), tool: "t".repeat(64), failed: { code: "C".repeat(64), message: "M".repeat(300) }, instruction: "I".repeat(4000) }),
      todos: { source: "user", handPlaced: false, changes: [], link: { url: `https://example.test/${"l".repeat(450)}`, label: "L".repeat(120) } },
      now: { text: "N".repeat(NOW_TEXT_MAX), at: 1, by: "worker" },
      doneSummary: "D".repeat(120),
      lastActivityAt: 1_700_000_000_000,
      newBranch: { name: "N".repeat(200), at: 1 },
      pr: { url: `https://example.test/${"u".repeat(400)}`, at: 2, goalId: "22222222-2222-4222-8222-000000000000" },
      afterTaskIds: ["33333333-3333-4333-8333-333333333333"],
      safeguards: [{ id: "s", at: 1, kind: "soft_warning", routine: false, command: "x".repeat(500), description: "y".repeat(200) }],
      history: Array.from({ length: 200 }, (_, h) => ({ id: `h${h}`, at: 1, kind: "stall", text: "h".repeat(200) })),
    }));
  }
  const w = buildLeadStateWire({
    doneCount: 0,
    state: store({ tasks, userMessages: messages, needsYou: items }),
    projectId: "p1", now: 1, storeUnreadable: false, storeWriteFailing: false, quiet: false, running: () => false,
  });
  const bytes = Buffer.byteLength(JSON.stringify(w));
  expect(bytes).toBeLessThanOrEqual(LEAD_STATE_MAX_BYTES);
  expect(w.tasks).toHaveLength(20);
  for (const t of w.tasks) expect(Buffer.byteLength(JSON.stringify(t))).toBeLessThanOrEqual(TASK_WIRE_TARGET_BYTES);
  // The count survives even where rows are shed.
  expect(w.tasks[0]).toMatchObject({ m: GOALS_AT_CAP });
});

test("a task over its share gives up the reasons for its goal changes before any goal row", () => {
  const withGoals = (over: object) => build(store({ tasks: [task({
    goals: Array.from({ length: 7 }, (_, g) => goal({ id: uuid("22222222", g), state: g === 0 ? "dropped" : "open", ...over })),
  })] })).tasks[0] as { goals: { id: string; changedBecause?: string }[] };
  const kept = withGoals({ changedBecause: "short" });
  expect(kept.goals.every((g) => g.changedBecause === "short")).toBe(true);
  const shed = withGoals({ changedBecause: "B".repeat(CHANGED_BECAUSE_MAX) });
  expect(shed.goals).toHaveLength(7);
  expect(shed.goals.every((g) => g.changedBecause === undefined)).toBe(true);
  expect(bytes(shed)).toBeLessThanOrEqual(TASK_WIRE_TARGET_BYTES);
});

test("a task over its share shortens why its session was not handed over before it drops a goal", () => {
  const failed = { code: "HAND_OVER_FAILED", message: "M".repeat(300) };
  const shown = (goals: number) => build(store({ tasks: [task({
    title: "T".repeat(TITLE_MAX), handOver: failedHandOver({ name: "N".repeat(60), failed }),
    goals: Array.from({ length: goals }, (_, g) => goal({ id: uuid("22222222", g), title: "G".repeat(TITLE_MAX), ref: "R".repeat(GOAL_REF_MAX) })),
  })] })).tasks[0] as unknown as { goals: unknown[]; handOver: { sessionId: string; step: string; failed: typeof failed } };
  expect(shown(1).handOver.failed).toEqual(failed);
  const counts = Array.from({ length: MAX_GOALS_PER_TASK }, (_, i) => i + 1);
  expect(counts.some((n) => { const t = shown(n); return t.goals.length === n && t.handOver.failed.message.length < 300; })).toBe(true);
  for (const n of counts) {
    const t = shown(n);
    expect(bytes(t)).toBeLessThanOrEqual(TASK_WIRE_TARGET_BYTES);
    expect(t.handOver).toMatchObject({ sessionId: "u1", step: "planned", failed: { code: failed.code } });
    if (t.goals.length < n) expect(t.handOver.failed.message.length).toBeLessThan(300);
  }
});

test("a finished task over its share keeps the goal that says it was merged", () => {
  const wire = (state: string) => build(store({ tasks: [task({
    state, ...(state === "done" ? { finishedAt: 1 } : {}),
    goals: [
      ...Array.from({ length: 12 }, (_, g) => goal({ id: uuid("22222222", g), title: "G".repeat(TITLE_MAX), state: "done" })),
      goal({ id: "merge", state: "done", proof: { kind: "merge", into: "main" } }),
    ],
  })] })).tasks[0] as { goals: { id: string }[] };
  expect(wire("done").goals.map((g) => g.id)).toEqual(["merge"]);
  expect(wire("working").goals).toEqual([]);
});

test("fifty maximum-size worker questions beside twenty full tasks still fit the frame", () => {
  const tasks: ReturnType<typeof task>[] = [];
  for (let i = 0; i < 20; i++) {
    const id = `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`;
    tasks.push(task({
      id, order: i, title: "T".repeat(TITLE_MAX), short: "S".repeat(SHORT_TITLE_MAX),
      goals: Array.from({ length: GOALS_AT_CAP }, (_, g) => goal({
        id: `22222222-2222-4222-8222-${String(i * 100 + g).padStart(12, "0")}`, title: "G".repeat(TITLE_MAX), ref: "R".repeat(GOAL_REF_MAX),
        changedBecause: "B".repeat(CHANGED_BECAUSE_MAX),
      })),
    }));
  }
  const rows = Array.from({ length: 50 }, (_, i) => needsYou({
    taskId: tasks[i % 20]!.id, kind: "worker_question", since: i + 1,
    question: {
      questionId: "q".repeat(200), kind: "multi_select", prompt: "P".repeat(QUESTION_PROMPT_MAX), isSecret: false,
      options: Array.from({ length: QUESTION_OPTIONS_MAX }, (_, o) => ({
        id: `${o}`.repeat(QUESTION_OPTION_ID_MAX).slice(0, QUESTION_OPTION_ID_MAX),
        label: "L".repeat(QUESTION_LABEL_MAX), description: "D".repeat(QUESTION_DESCRIPTION_MAX),
      })),
    },
  }));
  const w = buildLeadStateWire({
    doneCount: 0,
    state: store({ tasks, needsYou: rows }),
    projectId: "p1", now: 1, storeUnreadable: false, storeWriteFailing: false, quiet: false, running: () => false,
  });
  expect(Buffer.byteLength(JSON.stringify(w))).toBeLessThanOrEqual(LEAD_STATE_MAX_BYTES);
  expect(w.needsYou).toHaveLength(50);
});

test("once goals cannot shrink the frame, the oldest full question gives up its options first", () => {
  const options = Array.from({ length: QUESTION_OPTIONS_MAX }, (_, o) => ({
    id: `${o}`.repeat(QUESTION_OPTION_ID_MAX).slice(0, QUESTION_OPTION_ID_MAX),
    label: "L".repeat(QUESTION_LABEL_MAX), description: "D".repeat(QUESTION_DESCRIPTION_MAX),
  }));
  const question = { questionId: "q", kind: "multi_select" as const, prompt: "P".repeat(QUESTION_PROMPT_MAX) };
  const rows = [1, 2, 3].map((since) => needsYou({ kind: "worker_question", since, question: { ...question, options } }));
  // A draft never sheds goals, so its citations pad the frame byte for byte.
  const frameWith = (pad: number) => {
    const each = Math.floor(pad / MAX_GOALS_PER_TASK);
    const draft = task({
      state: "draft",
      goals: Array.from({ length: MAX_GOALS_PER_TASK }, (_, g) => goal({
        id: `22222222-2222-4222-8222-${String(g).padStart(12, "0")}`,
        citation: "C".repeat(each + (g === 0 ? pad - each * MAX_GOALS_PER_TASK : 0)),
      })),
    });
    return buildLeadStateWire({
    doneCount: 0,
      state: store({ tasks: [draft], needsYou: rows }),
      projectId: "p1", now: 1, storeUnreadable: false, storeWriteFailing: false, quiet: false, running: () => false,
    });
  };
  const bytes = (v: unknown) => Buffer.byteLength(JSON.stringify(v));
  const unpadded = bytes(frameWith(0));
  const oneList = bytes({ ...question, options }) - bytes({ ...question, more: QUESTION_OPTIONS_MAX });
  const w = frameWith(LEAD_STATE_MAX_BYTES - unpadded + Math.floor(oneList / 2));
  expect(bytes(w)).toBeLessThanOrEqual(LEAD_STATE_MAX_BYTES);
  const bySince = Object.fromEntries(w.needsYou.map((n) => [n.since, n.question!]));
  expect(bySince[1]!.options).toBeUndefined();
  expect(bySince[1]!.more).toBe(QUESTION_OPTIONS_MAX);
  expect(bySince[2]!.options).toHaveLength(QUESTION_OPTIONS_MAX);
  expect(bySince[3]!.options).toHaveLength(QUESTION_OPTIONS_MAX);
});

const MAX = LEAD_STATE_MAX_BYTES;
const bytes = (v: unknown) => Buffer.byteLength(JSON.stringify(v));
const uuid = (prefix: string, i: number) => `${prefix}-0000-4000-8000-${String(i).padStart(12, "0")}`.padStart(36, "0");
const build = (state: ReturnType<typeof store>, now = 1_000_000) =>
  buildLeadStateWire({ doneCount: 0, state, projectId: "p1", now, storeUnreadable: false, storeWriteFailing: false, quiet: false, running: () => true });

function fullTasks(count = 20) {
  return Array.from({ length: count }, (_, i) => task({
    id: uuid("00000000", i), order: i + 10, title: "T".repeat(TITLE_MAX), short: "S".repeat(SHORT_TITLE_MAX),
    goals: Array.from({ length: GOALS_AT_CAP }, (_, g) => goal({
      id: uuid("22222222", i * 100 + g), title: "G".repeat(TITLE_MAX), ref: "R".repeat(GOAL_REF_MAX),
      changedBecause: "B".repeat(CHANGED_BECAUSE_MAX),
    })),
  }));
}

/** A frame whose never-shed padding brings the unshed size to `MAX + over`. */
function overflowing(make: (pad: number) => ReturnType<typeof store>, over: number) {
  const unpadded = bytes(build(make(0)));
  return build(make(MAX - unpadded + over));
}
// Drafts never shed their goals, so their citations pad the frame byte for byte.
const padTasks = (pad: number) =>
  [0, 1].map((n) => {
    const share = Math.floor(pad / 2) + (n === 0 ? pad % 2 : 0);
    const each = Math.floor(share / MAX_GOALS_PER_TASK);
    return task({
      id: uuid("99999999", n), state: "draft", order: n,
      goals: Array.from({ length: MAX_GOALS_PER_TASK }, (_, g) => goal({
        id: uuid("22222222", 90_000 + n * 100 + g), citation: "C".repeat(each + (g === 0 ? share - each * MAX_GOALS_PER_TASK : 0)),
      })),
    });
  });

const maxPlain = () => ({
  prompt: "P".repeat(300),
  options: Array.from({ length: 4 }, (_, o) => ({
    label: "L".repeat(QUESTION_LABEL_MAX), detail: "D".repeat(QUESTION_DESCRIPTION_MAX),
    answer: { optionIds: [`${o}`.repeat(QUESTION_OPTION_ID_MAX).slice(0, QUESTION_OPTION_ID_MAX)] },
  })),
  recommended: 0,
});
const answeredByLead = (taskId: string, i: number) => needsYou({
  taskId, kind: "worker_question", since: 1, resolvedAt: 900_000 - i, answeredBy: "lead",
  question: { questionId: "q", kind: "text", prompt: "Q".repeat(500) },
  leadAnswer: { summary: "S".repeat(200), reason: "R".repeat(120), basis: { kind: "goal", goalTitle: "G".repeat(TITLE_MAX), at: 5 } },
});
const decisionRow = (i: number, over: Record<string, unknown> = {}) => ({
  id: uuid("dddddddd", i), text: "T".repeat(120), quote: "Q".repeat(500), sourceMessageId: "m1", scope: "project", taskId: null,
  scopeBy: "lead", state: "live", at: 1 + i, why: { quote: "W".repeat(500), sourceMessageId: "m1" }, ...over,
});

test("fifty maximum plain questions and ten lead answers beside twenty full tasks fit the frame", () => {
  const tasks = fullTasks();
  const rows = [
    ...Array.from({ length: 50 }, (_, i) => needsYou({
      taskId: tasks[i % 20]!.id, kind: "worker_question", since: i + 1, plain: maxPlain(),
      question: { questionId: "q", kind: "single_select", prompt: "P".repeat(QUESTION_PROMPT_MAX), options: Array.from({ length: QUESTION_OPTIONS_MAX }, (_, o) => ({ id: `o${o}`, label: "L".repeat(QUESTION_LABEL_MAX) })) },
    })),
    ...Array.from({ length: 10 }, (_, i) => answeredByLead(tasks[i]!.id, i)),
  ];
  const w = build(store({ tasks, needsYou: rows }));
  expect(bytes(w)).toBeLessThanOrEqual(MAX);
  expect(w.needsYou).toHaveLength(50);
});

test("a hundred messages with full triage fit the frame beside twenty full tasks", () => {
  const tasks = fullTasks();
  const ids = (n: number, o: number) => Array.from({ length: n }, (_, i) => uuid("00000000", o + i));
  const messages = Array.from({ length: 130 }, (_, i) => message({
    id: uuid("11111111", i), at: i, taskId: tasks[0]!.id, binding: "lead", text: "word ".repeat(80).trim(),
    triage: { outcome: "follow_up", taskIds: ids(5, 0), at: i, assumed: "A".repeat(120), forwardedAt: i, notThisAt: i },
    alsoTaskIds: ids(5, 5),
    answerTo: { needsYouId: uuid("33333333", i), question: "Q".repeat(200) },
  } as never));
  const w = build(store({ tasks, userMessages: messages }));
  expect(w.userMessages).toHaveLength(100);
  expect(bytes(w)).toBeLessThanOrEqual(MAX);
  expect(w.userMessages[99]!.triage).toBeDefined();
});

test("a full to-do list with closed items, a waiting plan and twenty change sets fits beside twenty full tasks", () => {
  const tasks = fullTasks();
  const items = Array.from({ length: 100 }, (_, i) => task({
    id: uuid("44444444", i), state: "draft", order: 100 + i, title: "I".repeat(TITLE_MAX), short: "S".repeat(SHORT_TITLE_MAX),
    todos: { source: "agent", handPlaced: false, why: "W".repeat(200), changes: [], suggested: { at: 1 } },
  }));
  const dropped = Array.from({ length: 100 }, (_, i) => task({
    id: uuid("55555555", i), state: "cancelled", finishedAt: 2, closedAt: 2, title: "D".repeat(TITLE_MAX),
    todos: { source: "user", handPlaced: false, changes: [], dropped: { at: i + 1, by: "user", reason: "R".repeat(120), leadSuggested: "L".repeat(120) } },
  }));
  const plan = {
    id: "pl", at: 1, status: "waiting", source: { kind: "file", path: "p".repeat(260) }, intro: "i", questionIds: [], leftOut: [],
    items: Array.from({ length: 30 }, () => ({
      title: "P".repeat(TITLE_MAX), short: "S", after: [],
      goals: [{ title: "g", quote: "q", proof: { kind: "merge", into: "main" }, expects: "E".repeat(300) }],
    })),
  };
  const w = build(store({
    tasks: [...tasks, ...items, ...dropped],
    todos: { keepGoing: true, imports: [], plans: [plan], leftOut: [], changeSets: [] },
  }));
  expect(bytes(w)).toBeLessThanOrEqual(MAX);
  expect(w.tasks).toHaveLength(20);
  expect(w.todos.items).toHaveLength(100);
  expect(w.todos.plans[0]!.itemTitles).toHaveLength(30);
  expect(w.todos.droppedCount).toBe(100);
});

test("worst-case decisions fit beside twenty full tasks", () => {
  const tasks = fullTasks();
  const decisions = Array.from({ length: 40 }, (_, i) => decisionRow(i, i % 3 === 0 ? { taskId: tasks[i % 20]!.id, scope: "task" } : {}));
  const w = build(store({ tasks, decisions }));
  expect(bytes(w)).toBeLessThanOrEqual(MAX);
  expect(w.tasks).toHaveLength(20);
  expect(w.decisions.length).toBeGreaterThan(0);
});

test("when the frame overflows the lead's answers go first, oldest first, before any decision", () => {
  const answers = Array.from({ length: 10 }, (_, i) => answeredByLead("00000000-0000-4000-8000-000000000001", i));
  const t = task({ id: "00000000-0000-4000-8000-000000000001" });
  const decisions = Array.from({ length: 5 }, (_, i) => decisionRow(i, { state: "undone", endedAt: 5, endedBy: "user" }));
  const w = overflowing((pad) => store({ tasks: [t, ...padTasks(pad)], needsYou: answers, decisions }), 300);
  expect(bytes(w)).toBeLessThanOrEqual(MAX);
  expect(w.leadAnswers.length).toBeLessThan(10);
  expect(w.leadAnswers.length).toBeGreaterThan(0);
  expect(w.decisions).toHaveLength(5);
  const kept = w.leadAnswers.map((a) => a.at);
  expect(kept).toEqual([...kept].sort((a, b) => b - a));
  expect(kept[0]).toBe(900_000);
});

test("ended decisions go before live quotes are clipped, and both before any goal", () => {
  const t = task({ id: "00000000-0000-4000-8000-000000000001", goals: [goal({ id: "22222222-2222-4222-8222-000000000001" })] });
  const ended = Array.from({ length: 40 }, (_, i) => decisionRow(i, { state: "dropped", endedAt: 10 + i, endedBy: "lead" }));
  const live = Array.from({ length: 10 }, (_, i) => decisionRow(100 + i));
  const make = (pad: number) => store({ tasks: [t, ...padTasks(pad)], decisions: [...ended, ...live] });
  const some = overflowing(make, 1_500);
  expect(bytes(some)).toBeLessThanOrEqual(MAX);
  const keptEnded = some.decisions.filter((d) => d.state !== "live");
  expect(keptEnded.length).toBeLessThan(40);
  expect(keptEnded.length).toBeGreaterThan(0);
  expect(keptEnded.map((d) => d.endedAt)).toContain(49);
  expect(some.decisions.filter((d) => d.state === "live").every((d) => d.quote.length === 200)).toBe(true);

  const all = overflowing(make, bytes(build(make(0)).decisions.filter((d) => d.state !== "live")) + 200);
  expect(bytes(all)).toBeLessThanOrEqual(MAX);
  expect(all.decisions.filter((d) => d.state !== "live")).toHaveLength(0);
  const live80 = all.decisions.filter((d) => d.state === "live");
  expect(live80.some((d) => d.quote.length === 80 && d.quoteClipped)).toBe(true);
  expect((all.tasks.find((x) => x.id === t.id) as any).goals).toHaveLength(1);
});

test("to-do history goes before any task data: dropped rows, left-out rows, then older change sets", () => {
  const owner = task({
    id: "00000000-0000-4000-8000-000000000001", state: "draft", order: 1, title: "O".repeat(TITLE_MAX),
    todos: {
      source: "user", handPlaced: false, confirmed: { at: 1, by: "card", okMessageId: "ok" },
      changes: Array.from({ length: 30 }, (_, i) => ({ id: `c${i}`, at: i + 1, actor: "lead", kind: "moved", detail: "d", reason: "R".repeat(200) })),
    },
  });
  const started = task({ id: "00000000-0000-4000-8000-000000000002", order: 0, goals: [goal({ id: "22222222-2222-4222-8222-000000000001" })] });
  const items = Array.from({ length: 99 }, (_, i) => task({
    id: uuid("44444444", i), state: "draft", order: 10 + i, title: "I".repeat(TITLE_MAX),
    todos: { source: "user", handPlaced: false, confirmed: { at: 1, by: "card", okMessageId: "ok" }, why: "W".repeat(200), changes: [] },
  }));
  const dropped = Array.from({ length: 20 }, (_, i) => task({
    id: uuid("55555555", i), state: "cancelled", finishedAt: 2, closedAt: 2, title: "D".repeat(TITLE_MAX),
    todos: { source: "user", handPlaced: false, changes: [], dropped: { at: i + 1, by: "user", reason: "R".repeat(120) } },
  }));
  const changeSets = Array.from({ length: 20 }, (_, i) => ({
    id: `cs${i}`, at: i + 1, nextUp: "none", changeIds: Array.from({ length: 20 }, (_, c) => `c${c}`),
  }));
  const leftOut = Array.from({ length: 20 }, (_, i) => ({ id: `lo${i}`, text: "T".repeat(120), why: "W".repeat(80), planId: "pl", at: i + 1 }));
  const w = build(store({
    tasks: [owner, started, ...items, ...dropped],
    todos: { keepGoing: false, imports: [], plans: [], leftOut, changeSets },
  }));
  expect(bytes(w)).toBeLessThanOrEqual(MAX);
  expect(w.todos.dropped).toHaveLength(0);
  expect(w.todos.leftOut).toHaveLength(0);
  expect(w.todos.changeSets.length).toBeLessThan(5);
  expect(w.todos.droppedCount).toBe(20);
  expect(w.todos.items).toHaveLength(100);
  expect((w.tasks[0] as any).goals).toHaveLength(1);
});

test("a plain wording sheds its option details before the agent's own options", () => {
  const rows = [1, 2, 3].map((since) => needsYou({
    kind: "worker_question", since, plain: maxPlain(),
    question: {
      questionId: "q", kind: "multi_select", prompt: "P".repeat(QUESTION_PROMPT_MAX),
      options: Array.from({ length: QUESTION_OPTIONS_MAX }, (_, o) => ({
        id: `${o}`.repeat(QUESTION_OPTION_ID_MAX).slice(0, QUESTION_OPTION_ID_MAX), label: "L".repeat(QUESTION_LABEL_MAX), description: "D".repeat(QUESTION_DESCRIPTION_MAX),
      })),
    },
  }));
  const w = overflowing((pad) => store({ tasks: [...padTasks(pad)], needsYou: rows }), 200);
  expect(bytes(w)).toBeLessThanOrEqual(MAX);
  const oldest = w.needsYou.find((n) => n.since === 1)!;
  expect(oldest.plain!.options.every((o) => o.detail === undefined)).toBe(true);
  expect(oldest.question!.options).toHaveLength(QUESTION_OPTIONS_MAX);
  expect(w.needsYou.find((n) => n.since === 3)!.plain!.options.every((o) => o.detail !== undefined)).toBe(true);
});

test("a frame still over the limit sheds the oldest no-proof blocker and keeps every card", () => {
  const rows = [1, 2, 3].map((since) => needsYou({ kind: "no_proof", since, detail: { blocker: "B".repeat(300) } }));
  const w = overflowing((pad) => store({ tasks: [...padTasks(pad)], needsYou: rows }), 200);
  expect(bytes(w)).toBeLessThanOrEqual(MAX);
  const bySince = Object.fromEntries(w.needsYou.map((n) => [n.since, n.detail]));
  expect(bySince[1]).toBeUndefined();
  expect(bySince[2]).toEqual({ blocker: "B".repeat(300) });
  expect(bySince[3]).toEqual({ blocker: "B".repeat(300) });
  expect(w.needsYou).toHaveLength(3);
});

test("a hundred to-do items with the longest links still fit the frame", () => {
  const items = Array.from({ length: 100 }, (_, i) => task({
    id: `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`, order: i + 1, state: "draft",
    title: "T".repeat(TITLE_MAX), short: "S".repeat(SHORT_TITLE_MAX),
    todos: {
      source: "user", handPlaced: false, changes: [], confirmed: { at: 1, by: "card", okMessageId: "ok" }, why: "W".repeat(200),
      link: { url: `https://example.test/${"l".repeat(450)}`, label: "L".repeat(120) },
    },
  }));
  const w = buildLeadStateWire({
    doneCount: 0,
    state: store({ tasks: items }), projectId: "p1", now: 1, storeUnreadable: false, storeWriteFailing: false, quiet: false, running: () => false,
  });
  expect(Buffer.byteLength(JSON.stringify(w))).toBeLessThanOrEqual(LEAD_STATE_MAX_BYTES);
  expect(w.todos.items).toHaveLength(100);
});

test("a frame over the limit drops the goals of finished tasks before those of running ones", () => {
  // Few enough goals that no task is over its own limit, and running tasks have the bigger ones, so size alone would pick them.
  const goals = 4;
  const frame = (count: number) => build(store({
    tasks: fullTasks(count).map((t, i) => (i % 2 === 0
      ? { ...t, goals: t.goals.slice(0, goals) }
      : { ...t, state: "done" as const, finishedAt: 1, goals: t.goals.slice(0, goals).map((g) => ({ ...g, title: "G".repeat(TITLE_MAX - 1) })) })),
  }));
  const shedIn = (w: ReturnType<typeof frame>) => w.tasks.filter((t) => t.goals.length < goals).map((t) => t.state);
  let count = 2;
  while (count < 200 && shedIn(frame(count)).length === 0) count += 1;
  const shed = shedIn(frame(count));
  expect(shed.length).toBeGreaterThan(0);
  expect(new Set(shed)).toEqual(new Set(["done"]));
});

test("a message cited by every task gives up its older task ids before any task gives up its goals", () => {
  const tasks = fullTasks();
  const cited = Array.from({ length: 299 }, (_, i) => uuid("66666666", i));
  const messages = Array.from({ length: 3 }, (_, i) => message({ id: uuid("11111111", i), taskId: tasks[0]!.id, binding: "lead", text: "always", alsoTaskIds: cited } as never));
  const plain = build(store({ tasks }));
  const w = build(store({ tasks, userMessages: messages }));
  expect(bytes(w)).toBeLessThanOrEqual(MAX);
  expect(w.tasks.map((t) => (t as { goals: unknown[] }).goals.length)).toEqual(plain.tasks.map((t) => (t as { goals: unknown[] }).goals.length));
  expect(w.userMessages[0]!.alsoTaskIds).toEqual(cited.slice(-5));
});
