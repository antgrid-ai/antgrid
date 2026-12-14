import { expect, test } from "bun:test";
import { AREA_MAX, GOAL_REF_MAX, LEAD_STATE_MAX_BYTES, MAX_GOALS_PER_TASK, NOW_TEXT_MAX, QUESTION_DESCRIPTION_MAX, QUESTION_LABEL_MAX, QUESTION_OPTION_ID_MAX, QUESTION_OPTIONS_MAX, QUESTION_PROMPT_MAX, TASK_WIRE_TARGET_BYTES, SHORT_TITLE_MAX, TITLE_MAX } from "../../src/lead/contracts";
import { buildLeadStateWire } from "../../src/lead/wire";
import { goal, message, needsYou, store, task } from "./wire-fixtures";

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
        quote: "Q".repeat(500), citation: "C".repeat(2000),
      })),
      now: { text: "N".repeat(NOW_TEXT_MAX), at: 1, by: "lead" },
      doneSummary: "D".repeat(120),
      lastActivityAt: 1_700_000_000_000,
      integration: { base: "development", state: "merged", mergedSha: "a".repeat(40) },
      dependsOnTaskId: "33333333-3333-4333-8333-333333333333",
      safeguards: [{ id: "s", at: 1, kind: "soft_warning", routine: false, command: "x".repeat(500), description: "y".repeat(200) }],
      history: Array.from({ length: 200 }, (_, h) => ({ id: `h${h}`, at: 1, kind: "stall", text: "h".repeat(200) })),
    }));
  }
  const w = buildLeadStateWire({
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

test("fifty maximum-size worker questions beside twenty full tasks still fit the frame", () => {
  const tasks: ReturnType<typeof task>[] = [];
  for (let i = 0; i < 20; i++) {
    const id = `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`;
    tasks.push(task({
      id, order: i, title: "T".repeat(TITLE_MAX), short: "S".repeat(SHORT_TITLE_MAX),
      goals: Array.from({ length: GOALS_AT_CAP }, (_, g) => goal({
        id: `22222222-2222-4222-8222-${String(i * 100 + g).padStart(12, "0")}`, title: "G".repeat(TITLE_MAX), ref: "R".repeat(GOAL_REF_MAX),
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
