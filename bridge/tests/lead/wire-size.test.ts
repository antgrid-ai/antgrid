import { expect, test } from "bun:test";
import { AREA_MAX, GOAL_REF_MAX, LEAD_STATE_MAX_BYTES, MAX_GOALS_PER_TASK, NOW_TEXT_MAX, TASK_WIRE_TARGET_BYTES, SHORT_TITLE_MAX, TITLE_MAX } from "../../src/lead/contracts";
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
